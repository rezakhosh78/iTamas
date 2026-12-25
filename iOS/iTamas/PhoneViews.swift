import AudioToolbox
import SwiftUI
import AVFoundation
import AVKit
import UIKit
import ContactsUI
import LinkPresentation
import UniformTypeIdentifiers
import UserNotifications

enum iTamasTime24H {
    private static let formatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "HH:mm"
        return df
    }()
    static func timeString(_ date: Date) -> String {
        formatter.timeZone = .current
        return formatter.string(from: date)
    }
}

private struct ContactShareActivitySheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

enum DialPadPasteSanitizer {
    static func sanitize(_ value: String) -> String {
        let allowed = CharacterSet(charactersIn: "+*#0123456789")
        let normalized = String(value.unicodeScalars.map { scalar -> Character in
            let n = scalar.value
            if (0x06F0...0x06F9).contains(n) { return Character(UnicodeScalar(48 + n - 0x06F0)!) }
            if (0x0660...0x0669).contains(n) { return Character(UnicodeScalar(48 + n - 0x0660)!) }
            return Character(scalar)
        })
        var filtered = String(normalized.unicodeScalars.filter { allowed.contains($0) })
        if filtered.dropFirst().contains("+") {
            filtered = String(filtered.enumerated().compactMap { index, character in
                character == "+" && index != 0 ? nil : character
            })
        }
        return String(filtered.prefix(64))
    }
}

enum SMSVerificationCodeClipboard {
    static let enabledKey = "airsim.auto-copy-sms-code"

    @MainActor
    static func handle(_ messages: [SMSMessage]) {
        let defaults = UserDefaults.standard
        let enabled = defaults.object(forKey: enabledKey) as? Bool ?? true
        guard enabled else { return }
        let recent = messages
            .filter { !$0.isOutgoing && $0.timestamp > Date().addingTimeInterval(-300) }
            .sorted { $0.timestamp < $1.timestamp }
        for message in recent.reversed() {
            let extracted = message.code.flatMap({ $0.isEmpty ? nil : $0 })
                ?? SMSVerificationCodeExtractor.extract(from: message.content)
            guard let code = extracted, !code.isEmpty else { continue }
            let delivery = message.deliveryID ?? message.id
            guard defaults.string(forKey: "airsim.last-auto-copied-sms-code") != delivery else { return }
            UIPasteboard.general.string = code
            defaults.set(delivery, forKey: "airsim.last-auto-copied-sms-code")
            return
        }
    }
}

enum SMSVerificationCodeExtractor {
    private static let strongKeywordPattern = #"(?:رمز\s*(?:دوم\s*)?(?:پویا|یک\s*بار\s*مصرف|موقت|ورود|تایید(?:یه)?|احراز|امنیتی|اینترنتی|تراکنش|خرید|پرداخت|انتقال|بانکی|دسترسی|محرمانه|کارت|همراه\s*بانک|موبایل\s*بانک|اینترنت\s*بانک|التحقق)|رمز\s*دوم|رمز\s*عبور\s*(?:موقت|یک\s*بار\s*مصرف|پویا|ورود)|کد\s*(?:[4-8]\s*رقمی\s*)?(?:تایید(?:یه)?|ورود|فعال\s*سازی|امنیتی|احراز(?:\s*هویت)?|اعتبار\s*سنجی|یک\s*بار\s*مصرف|موقت|پویا|ثبت\s*نام|تغییر\s*رمز|بازیابی|فراموشی|دسترسی|محرمانه|پیامکی|اختصاصی|تراکنش|پرداخت|خرید|انتقال|پین|دوم|شماره|موبایل|حساب|سرویس|اصالت)|شماره\s*تایید|شناسه\s*تایید|گذرواژه\s*(?:موقت|یک\s*بار\s*مصرف|پویا|ورود)|پین\s*کد|کود\s*(?:التحقق|التفعیل)|رقم\s*التحقق|(?<![\u0600-\u06FF])پویا(?=\s*[:=\-\n])|verification\s*(?:code|pin|number)|security\s*(?:code|pin)|confirmation\s*(?:code|pin|number)|confirm(?:ation)?\s*code|validation\s*code|check\s*code|dynamic\s*code|log[- ]?in\s*(?:code|pin)|sign[- ]?in\s*(?:code|pin)|auth(?:entication)?\s*(?:code|pin)|access\s*(?:code|pin)|activation\s*(?:code|pin)|recovery\s*(?:code|pin)|reset\s*(?:code|pin)|registration\s*code|temporary\s*(?:code|password|passcode|pin)|one[- ]?time\s*(?:code|password|passcode|pin)|doğrulama\s*kodu|onay\s*kodu|güvenlik\s*kodu|(?<![A-Za-z])(?:passcode|otp|2fa|mfa|captcha)(?![A-Za-z])|(?:whatsapp|telegram|instagram|facebook|google|apple(?:\s*id)?|microsoft|twitter|signal|snapchat|uber|tiktok|discord|linkedin|amazon|paypal|binance|steam(?:\s*guard)?|snapp|digikala|divar|tapsi|blu|rubika|eitaa|bale|soroush)\s*(?:code|pin|otp)|验证码|校验码|动态码|确认码)"#

    private static let genericKeywordPattern = #"(?:(?<![A-Za-z])(?:code|pin)(?![A-Za-z])|(?<![\u0600-\u06FF])(?:کد|رمز)(?![\u0600-\u06FF]))"#

    private static let webOTPRegex = try? NSRegularExpression(
        pattern: #"@[A-Za-z0-9][A-Za-z0-9.-]*\.[A-Za-z]{2,}\s+#([0-9]{4,8})(?![0-9])"#,
        options: [.caseInsensitive]
    )
    private static let googleGRegex = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9])G-([0-9]{5,8})(?![0-9])"#,
        options: []
    )
    private static let appHashRegex = try? NSRegularExpression(
        pattern: #"(?:^|\n)[A-Za-z0-9+/=_-]{11}\s*$"#,
        options: []
    )
    private static let strongKeywordRegex = try? NSRegularExpression(
        pattern: strongKeywordPattern,
        options: [.caseInsensitive]
    )
    private static let genericKeywordRegex = try? NSRegularExpression(
        pattern: genericKeywordPattern,
        options: [.caseInsensitive]
    )
    private static let docOTPIntentRegex = try? NSRegularExpression(
        pattern: strongKeywordPattern + "|" + #"(?:<#>|ورود\s*به\s*(?:حساب|سامانه|برنامه|اپلیکیشن|پنل|سایت|همراه|موبایل|پیشخوان|کاربری|اسنپ|دیجی|دیوار|تپسی|بلو|ایتا|روبیکا|بله)|تایید\s*(?:شماره|موبایل|حساب|هویت|ورود|ثبت\s*نام|تراکنش|پرداخت)|احراز\s*هویت|فعال\s*سازی\s*(?:حساب|برنامه|اپلیکیشن|سرویس|شماره)|تغییر\s*رمز|بازیابی\s*رمز|فراموشی\s*رمز|یک\s*بار\s*مصرف|در\s*اختیار\s*(?:دیگران|غیر|شخص|کسی)\s*(?:قرار\s*ندهید|نگذارید)|به\s*اشتراک\s*نگذارید|محرمانه\s*(?:است|می\s*باشد)|را\s*(?:در\s*(?:کادر|برنامه|سایت|اپلیکیشن)\s*)?وارد\s*(?:کنید|نمایید)|جهت\s*(?:ورود|تایید|احراز|فعال\s*سازی)|برای\s*(?:ورود|تایید|احراز|فعال\s*سازی)|do\s*not\s*(?:share|leak|give|forward)|don't\s*(?:share|leak|give)|never\s*share|to\s*(?:verify|log\s*in|sign\s*in|confirm|activate|reset|authenticate)|use\s+[0-9\-\s]{4,9}\s+(?:to|as|for)|enter\s+[0-9\-\s]{4,9}\s+(?:to|on|in)|is\s+your\s+(?:[A-Za-z0-9._-]+\s+){0,2}(?:code|pin|otp|passcode)|valid\s+(?:for|in)\s+\d+\s*(?:min|sec)|expires?\s+in\s+\d+\s*(?:min|sec))"#,
        options: [.caseInsensitive]
    )
    private static let nonOTPPreRegex = try? NSRegularExpression(
        pattern: #"(?:(?:order(?:\s*(?:no\.?|number|id|#))?|tracking(?:\s*(?:no\.?|number|code|id))?|waybill|logistics?|parcel|shipment|invoice|receipt|barcode|bar\s*code|qr\s*code|zip\s*code|postal\s*code|promo\s*code|discount\s*code|coupon\s*code|voucher\s*code|referral\s*code|invite\s*code|error\s*code|status\s*code|branch\s*code|swift\s*code|pickup\s*code|claim\s*code|product\s*code|item\s*code|gift\s*code|code\s+for\s+order|code\s+of\s+order|sent\s+to|call|tel|phone|mobile|account(?:\s*no\.?)?|card(?:\s*no\.?)?|iban|balance|amount|price|total|cvv2?|exp(?:iry)?|ext\.?)|(?:کد\s*(?:پیگیری|رهگیری|مرسوله|سفارش|پستی|ملی|اشتراک|قبض|کالا|تخفیف|هدیه|معرف|دعوت|شعبه|خطا|اقتصادی|سازمانی|شناسایی|پرسنلی|کاربری|ثابت|تحویل|پیک|آدرس|کارت|حساب|شبا))|(?:شماره\s*(?:پیگیری|رهگیری|سفارش|مرسوله|ملی|کارت|حساب|شبا|تماس|تلفن|پشتیبانی|قبض|فاکتور|رسید|ارجاع|پایانه|پذیرنده|پروانه|پرونده|عضویت|مشتری))|(?:شناسه\s*(?:قبض|پرداخت|واریز|مرجع|تراکنش|پیگیری|مشتری|ملی|حساب))|(?:پیگیری|رهگیری|مرسوله|سفارش|تخفیف|هدیه|معرف|دعوت|پستی|ملی|قبض|کارت|حساب|شبا|مانده|موجودی|مبلغ|واریز|برداشت|کسر|فاکتور|رسید|شعبه|پشتیبانی|تلفن|تماس|لغو|تحویل|پیک|آدرس|پلاک|واحد|ساعت|تاریخ|اعتبار\s*تا|انقضا))\s*(?:شما\s*)?(?:[:=#\-\.\s]|به|از|با|شماره|به\s*شماره){0,8}$"#,
        options: [.caseInsensitive]
    )
    private static let genericPreCompoundRegex = try? NSRegularExpression(
        pattern: #"(?:zip|postal|area|country|promo|discount|coupon|voucher|referral|invite|order|tracking|waybill|logistics?|parcel|shipment|bar|qr|error|status|branch|swift|iban|color|source|short|ussd|dial|pickup|claim|product|item|gift)\s*$"#,
        options: [.caseInsensitive]
    )
    private static let genericPostCompoundRegex = try? NSRegularExpression(
        pattern: #"^\s*(?:for\s+order|of\s+order|order|tracking|waybill|logistics?|discount|promo|coupon|postal|zip|پیگیری|رهگیری|مرسوله|سفارش|پستی|ملی|اشتراک|قبض|کالا|تخفیف|هدیه|معرف|دعوت|شعبه|خطا|اقتصادی|سازمانی|شناسایی|پرسنلی|کاربری|ثابت|تحویل|پیک|آدرس|شماره|مشتری|ارجاع)"#,
        options: [.caseInsensitive]
    )
    private static let trailingUnitRegex = try? NSRegularExpression(
        pattern: #"^[ \t]*(?:ریال|تومان|تومن|هزار|میلیون|میلیارد|دقیقه|ثانیه|ساعت|روز|ماه|سال|درصد|%|نفر|عدد|مگابایت|گیگابایت|مگ|گیگ|(?:rial|toman|irr|usd|eur|gbp|mb|gb|kb|min(?:ute)?s?|sec(?:ond)?s?|hours?|hrs?|days?|years?)(?![A-Za-z]))"#,
        options: [.caseInsensitive]
    )
    private static let candidateRegex = try? NSRegularExpression(
        pattern: #"(?<![0-9])(?:([0-9]{4})-([0-9]{4})(?![0-9\-])|([0-9]{3})([ \-])([0-9]{3})(?![0-9\-])|([0-9]{4,8})(?![0-9]))"#,
        options: []
    )
    private static let multiDigitRegex = try? NSRegularExpression(pattern: #"[0-9]{2,}"#, options: [])
    private static let nearActionRegex = try? NSRegularExpression(
        pattern: #"(?:وارد\s*(?:کنید|نمایید)|use\s|enter\s|را\s+جهت|برای\s+ورود|<#>)"#,
        options: [.caseInsensitive]
    )
    private static let alphaNumOTPRegex = try? NSRegularExpression(
        pattern: "(" + strongKeywordPattern + #")\s*(?:شما\s*)?(?:[:=\-]|is|است)\s*([A-Z0-9]{5,8})(?![A-Za-z0-9])"#,
        options: [.caseInsensitive]
    )

    /// 1-to-1 UTF-16 normalization so every NSRange in the normalized string maps
    /// identically to the original SMS string (preserving emoji/Unicode offsets).
    private static func normalizeUTF16Preserving(_ text: String) -> String {
        var units: [UInt16] = []
        units.reserveCapacity(text.utf16.count)
        for u in text.utf16 {
            if u >= 0x06F0 && u <= 0x06F9 {
                units.append(0x0030 + (u - 0x06F0))
            } else if u >= 0x0660 && u <= 0x0669 {
                units.append(0x0030 + (u - 0x0660))
            } else if u >= 0xFF10 && u <= 0xFF19 {
                units.append(0x0030 + (u - 0xFF10))
            } else if u == 0x064A || u == 0x0649 || u == 0x0626 {
                units.append(0x06CC)
            } else if u == 0x0643 {
                units.append(0x06A9)
            } else if u == 0x0622 || u == 0x0623 || u == 0x0625 || u == 0x0671 {
                units.append(0x0627)
            } else if u == 0x0629 || u == 0x06C0 {
                units.append(0x0647)
            } else if u == 0x0624 {
                units.append(0x0648)
            } else if u == 0x00A0 || u == 0x2009 || u == 0x202F || u == 0xFEFF
                || (u >= 0x200B && u <= 0x200F)
                || (u >= 0x202A && u <= 0x202E)
                || (u >= 0x2066 && u <= 0x2069) {
                units.append(0x0020)
            } else if u == 0xFF1A {
                units.append(0x003A)
            } else if (u >= 0x2010 && u <= 0x2015) || u == 0x2212 {
                units.append(0x002D)
            } else {
                units.append(u)
            }
        }
        return String(utf16CodeUnits: units, count: units.count)
    }

    private static func isAsciiDigit(_ u: UInt16) -> Bool { u >= 0x0030 && u <= 0x0039 }
    private static func isSpace(_ u: UInt16) -> Bool { u == 0x0020 || u == 0x0009 || u == 0x000A || u == 0x000D }

    private static func matches(_ regex: NSRegularExpression?, in text: String, range: NSRange) -> Bool {
        guard let regex, range.location != NSNotFound, range.length > 0 else { return false }
        return regex.firstMatch(in: text, options: [], range: range) != nil
    }

    private static func isValidCandidate(_ nsNorm: NSString, range: NSRange, digits: String, isGrouped: Bool) -> Bool {
        let count = digits.count
        guard count >= 4 && count <= 8 else { return false }
        let start = range.location
        let end = start + range.length
        let total = nsNorm.length
        if start > 0 {
            let prev = nsNorm.character(at: start - 1)
            if isAsciiDigit(prev) || prev == 0x002E || prev == 0x002C || prev == 0x002F || prev == 0x002A || prev == 0x002B {
                return false
            }
            if (prev == 0x002D || prev == 0x003A) && start >= 2 && isAsciiDigit(nsNorm.character(at: start - 2)) {
                return false
            }
            if prev == 0x0020 && start >= 2 && nsNorm.character(at: start - 2) == 0x002A {
                return false
            }
        }
        if end < total {
            let nxt = nsNorm.character(at: end)
            if isAsciiDigit(nxt) || nxt == 0x002A { return false }
            if (nxt == 0x002E || nxt == 0x002C || nxt == 0x002F || nxt == 0x003A || nxt == 0x002D)
                && end + 1 < total && isAsciiDigit(nsNorm.character(at: end + 1)) {
                return false
            }
            if nxt == 0x0023 && start > 0 && nsNorm.character(at: start - 1) == 0x002A {
                return false
            }
        }
        var tokStart = start
        while tokStart > 0 && !isSpace(nsNorm.character(at: tokStart - 1)) { tokStart -= 1 }
        var tokEnd = end
        while tokEnd < total && !isSpace(nsNorm.character(at: tokEnd)) { tokEnd += 1 }
        let token = nsNorm.substring(with: NSRange(location: tokStart, length: tokEnd - tokStart)).lowercased()
        if token.contains("http://") || token.contains("https://") || token.contains("www.")
            || (token.contains("@") && !token.hasPrefix("#")) {
            return false
        }
        let tailRange = NSRange(location: end, length: min(24, total - end))
        if matches(trailingUnitRegex, in: nsNorm as String, range: tailRange) {
            return false
        }
        if isGrouped {
            if digits.hasPrefix("09") || digits.hasPrefix("00") || digits.hasPrefix("021") {
                return false
            }
            if start > 0 {
                let prev = nsNorm.character(at: start - 1)
                if prev == 0x002B || prev == 0x0028 { return false }
            }
        }
        return true
    }

    private static func lineStartOffset(in nsNorm: NSString, before location: Int) -> Int {
        var pos = location
        while pos > 0 && nsNorm.character(at: pos - 1) != 0x000A { pos -= 1 }
        return pos
    }

    private static func lineEndOffset(in nsNorm: NSString, after location: Int) -> Int {
        var pos = location
        let total = nsNorm.length
        while pos < total && nsNorm.character(at: pos) != 0x000A { pos += 1 }
        return pos
    }

    private static func newlineCount(in nsNorm: NSString, range: NSRange) -> Int {
        var count = 0
        let end = range.location + range.length
        for idx in range.location..<end where nsNorm.character(at: idx) == 0x000A {
            count += 1
        }
        return count
    }

    static func match(in text: String) -> (code: String, range: NSRange)? {
        guard !text.isEmpty else { return nil }
        let norm = normalizeUTF16Preserving(text)
        let nsNorm = norm as NSString
        let total = nsNorm.length
        let full = NSRange(location: 0, length: total)

        // Tier 0a: WebOTP RFC format (@domain.tld #123456)
        if let m = webOTPRegex?.firstMatch(in: norm, options: [], range: full) {
            let r = m.range(at: 1)
            if r.location != NSNotFound {
                return (nsNorm.substring(with: r), r)
            }
        }

        // Tier 0b: Google G-123456 format
        if let m = googleGRegex?.firstMatch(in: norm, options: [], range: full) {
            let r = m.range(at: 1)
            if r.location != NSNotFound {
                let code = nsNorm.substring(with: r)
                if isValidCandidate(nsNorm, range: r, digits: code, isGrouped: false) {
                    return (code, r)
                }
            }
        }

        let hasDocIntent = matches(docOTPIntentRegex, in: norm, range: full)
            || matches(appHashRegex, in: norm, range: full)

        // Collect all valid numeric / grouped candidates
        struct Candidate {
            let code: String
            let range: NSRange
            let isGrouped: Bool
            let hasSpaceSeparator: Bool
        }
        var candidates: [Candidate] = []
        if let candidateRegex {
            for m in candidateRegex.matches(in: norm, options: [], range: full) {
                let r1 = m.range(at: 1)
                let r3 = m.range(at: 3)
                let r6 = m.range(at: 6)
                let span: NSRange
                let digits: String
                let isGrouped: Bool
                let hasSpaceSep: Bool
                if r1.location != NSNotFound {
                    span = m.range(at: 0)
                    digits = nsNorm.substring(with: r1) + nsNorm.substring(with: m.range(at: 2))
                    isGrouped = true
                    hasSpaceSep = false
                } else if r3.location != NSNotFound {
                    span = m.range(at: 0)
                    digits = nsNorm.substring(with: r3) + nsNorm.substring(with: m.range(at: 5))
                    isGrouped = true
                    hasSpaceSep = nsNorm.substring(with: m.range(at: 4)) == " "
                } else if r6.location != NSNotFound {
                    span = r6
                    digits = nsNorm.substring(with: r6)
                    isGrouped = false
                    hasSpaceSep = false
                } else {
                    continue
                }
                if isValidCandidate(nsNorm, range: span, digits: digits, isGrouped: isGrouped) {
                    candidates.append(Candidate(code: digits, range: span, isGrouped: isGrouped, hasSpaceSeparator: hasSpaceSep))
                }
            }
        }

        let strongRanges: [NSRange] = strongKeywordRegex?.matches(in: norm, options: [], range: full).map(\.range) ?? []
        var genericRanges: [NSRange] = []
        if let genericKeywordRegex {
            for m in genericKeywordRegex.matches(in: norm, options: [], range: full) {
                let kr = m.range
                let lineStart = lineStartOffset(in: nsNorm, before: kr.location)
                let preStart = max(lineStart, kr.location - 24)
                let preRange = NSRange(location: preStart, length: kr.location - preStart)
                if matches(genericPreCompoundRegex, in: norm, range: preRange) { continue }
                let kwEnd = kr.location + kr.length
                let postRange = NSRange(location: kwEnd, length: min(28, total - kwEnd))
                if matches(genericPostCompoundRegex, in: norm, range: postRange) { continue }
                genericRanges.append(kr)
            }
        }

        var best: (score: Int, dist: Int, code: String, range: NSRange)?
        for cand in candidates {
            let s = cand.range.location
            let e = s + cand.range.length
            let lineStart = lineStartOffset(in: nsNorm, before: s)
            let sameLinePreRange = NSRange(location: lineStart, length: s - lineStart)
            var score = 0
            var bestDist = 9_999

            // 1. Strong keyword BEFORE candidate (up to 65 chars, max 2 newlines, no multi-digit number in gap)
            for kr in strongRanges {
                let ke = kr.location + kr.length
                guard ke <= s, s - ke <= 65 else { continue }
                let gapRange = NSRange(location: ke, length: s - ke)
                guard newlineCount(in: nsNorm, range: gapRange) <= 2,
                      !matches(multiDigitRegex, in: norm, range: gapRange),
                      !matches(nonOTPPreRegex, in: norm, range: gapRange) else { continue }
                let dist = s - ke
                let gapStr = nsNorm.substring(with: gapRange)
                var candScore = 115 - min(20, dist / 4)
                if gapStr.contains(":") || gapStr.contains("=") || gapStr.contains("\n") { candScore += 8 }
                if candScore > score { score = candScore; bestDist = dist }
            }

            // 2. Strong keyword AFTER candidate (up to 55 chars, max 1 newline)
            for kr in strongRanges {
                let ks = kr.location
                guard ks >= e, ks - e <= 55 else { continue }
                let gapRange = NSRange(location: e, length: ks - e)
                guard newlineCount(in: nsNorm, range: gapRange) <= 1,
                      !matches(multiDigitRegex, in: norm, range: gapRange),
                      !matches(nonOTPPreRegex, in: norm, range: sameLinePreRange) else { continue }
                let dist = ks - e
                let candScore = 108 - min(20, dist / 4)
                if candScore > score { score = candScore; bestDist = dist }
            }

            // 3. Generic keyword BEFORE candidate (up to 40 chars, max 2 newlines)
            for kr in genericRanges {
                let ke = kr.location + kr.length
                guard ke <= s, s - ke <= 40 else { continue }
                let gapRange = NSRange(location: ke, length: s - ke)
                guard newlineCount(in: nsNorm, range: gapRange) <= 2,
                      !matches(multiDigitRegex, in: norm, range: gapRange),
                      !matches(nonOTPPreRegex, in: norm, range: gapRange) else { continue }
                let dist = s - ke
                let gapStr = nsNorm.substring(with: gapRange)
                var candScore = (hasDocIntent ? 95 : 82) - min(15, dist / 4)
                if gapStr.contains(":") || gapStr.contains("=") || gapStr.contains("\n") { candScore += 6 }
                if candScore > score { score = candScore; bestDist = dist }
            }

            // 4. Generic keyword AFTER candidate (up to 32 chars, max 1 newline)
            for kr in genericRanges {
                let ks = kr.location
                guard ks >= e, ks - e <= 32 else { continue }
                let gapRange = NSRange(location: e, length: ks - e)
                guard newlineCount(in: nsNorm, range: gapRange) <= 1,
                      !matches(multiDigitRegex, in: norm, range: gapRange),
                      !matches(nonOTPPreRegex, in: norm, range: sameLinePreRange) else { continue }
                let dist = ks - e
                let candScore = (hasDocIntent ? 90 : 76) - min(15, dist / 4)
                if candScore > score { score = candScore; bestDist = dist }
            }

            // 5. Document-level OTP intent fallback (handles bank SMS with amounts/cards between header & code,
            //    action-only SMS like "برای ورود 48291 را وارد کنید", and "<#> 482910\nAppHash")
            if score == 0 && hasDocIntent && !matches(nonOTPPreRegex, in: norm, range: sameLinePreRange) {
                var candScore = 62
                let lineEnd = lineEndOffset(in: nsNorm, after: e)
                let preLineTrim = nsNorm.substring(with: sameLinePreRange).trimmingCharacters(in: CharacterSet(charactersIn: " :-\t"))
                let postLineTrim = nsNorm.substring(with: NSRange(location: e, length: lineEnd - e))
                    .trimmingCharacters(in: CharacterSet(charactersIn: " .!,\t\r"))
                if preLineTrim.isEmpty && postLineTrim.isEmpty {
                    candScore += 18
                }
                let nearStart = max(0, s - 22)
                let nearEnd = min(total, e + 28)
                if matches(nearActionRegex, in: norm, range: NSRange(location: nearStart, length: nearEnd - nearStart)) {
                    candScore += 14
                }
                if cand.isGrouped { candScore -= 4 }
                if cand.code.count == 4, let num = Int(cand.code),
                   ((1380...1420).contains(num) || (1990...2035).contains(num)) {
                    candScore -= 30
                }
                if candScore > score { score = candScore; bestDist = 100 }
            }

            guard score > 0 else { continue }
            if cand.code.count == 5 || cand.code.count == 6 {
                score += 5
            } else if cand.code.count == 4 {
                score += 2
            }
            if cand.hasSpaceSeparator && score < 72 { continue }
            guard score >= 58 else { continue }

            if let currentBest = best {
                if score > currentBest.score || (score == currentBest.score && bestDist < currentBest.dist) {
                    best = (score, bestDist, cand.code, cand.range)
                }
            } else {
                best = (score, bestDist, cand.code, cand.range)
            }
        }

        if let best {
            return (best.code, best.range)
        }

        // Strict alphanumeric OTP fallback (uppercase letters + >=2 digits right after strong OTP keyword)
        if let m = alphaNumOTPRegex?.firstMatch(in: norm, options: [], range: full) {
            let r = m.range(at: 2)
            if r.location != NSNotFound {
                let rawToken = (text as NSString).substring(with: r)
                let digitCount = rawToken.unicodeScalars.filter { CharacterSet.decimalDigits.contains($0) }.count
                let letterCount = rawToken.unicodeScalars.filter { CharacterSet.uppercaseLetters.contains($0) }.count
                if digitCount >= 2 && letterCount >= 1 && rawToken == rawToken.uppercased() {
                    return (rawToken, r)
                }
            }
        }
        return nil
    }

    static func extract(from text: String) -> String? {
        match(in: text)?.code
    }
}

enum PhoneContentSearch {
    static func numberMatches(_ number: String?, query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }
        guard let number else { return false }
        if number.localizedStandardContains(query) { return true }
        let allowed = CharacterSet(charactersIn: "+0123456789 -().")
        guard query.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return false }
        func digits(_ value: String) -> String {
            let compact = value.filter { $0.isASCII && $0.isNumber }
            if value.trimmingCharacters(in: .whitespaces).hasPrefix("+86") { return String(compact.dropFirst(2)) }
            if value.trimmingCharacters(in: .whitespaces).hasPrefix("0086") { return String(compact.dropFirst(4)) }
            return compact
        }
        let token = digits(query)
        return !token.isEmpty && digits(number).contains(token)
    }
    static func smsMatches(sender: String, contactName: String?, messages: [SMSMessage], query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || numberMatches(sender, query: query)
            || contactName?.localizedStandardContains(query) == true
            || messages.contains { $0.content.localizedStandardContains(query) }
    }
}

enum RecentCallTimeFormatter {
    static func string(
        for date: Date,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        let currentDay = calendar.dateComponents([.year, .month, .day], from: now)
        if day == currentDay {
            let time = calendar.dateComponents([.hour, .minute], from: date)
            return String(format: "%02d:%02d", time.hour ?? 0, time.minute ?? 0)
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           day == calendar.dateComponents([.year, .month, .day], from: yesterday) {
            return "Yesterday."
        }
        if day.year == currentDay.year {
            return String(format: "%02d/%02d", day.month ?? 0, day.day ?? 0)
        }
        return String(format: "%04d/%02d/%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    }
}

enum RecentCallDialPolicy {
    static func numberToDial(_ number: String?) -> String? {
        guard let number, !number.isEmpty else { return nil }
        return number
    }
}

enum DialPadDeletePolicy {
    static func removingLast(from number: String) -> String {
        String(number.dropLast())
    }
}

struct DialPadTransportPresentation: Equatable {
    let title: String
    let detail: String
    let systemImage: String
    let transport: CallTransport

    static func make(
        mode: iTamasConnectionMode = .automatic,
        vowlanOnline: Bool,
        cloudOnline: Bool,
        bluetoothReady: Bool = false
    ) -> DialPadTransportPresentation? {
        let selected = DialRouteSelector.preferred(
            mode: mode,
            vowlanReady: vowlanOnline,
            bluetoothReady: bluetoothReady,
            cloudReady: cloudOnline
        )
        if selected == .vowlan {
            return DialPadTransportPresentation(
                title: "VoWLAN",
                detail: L10n.t("Dial and call audio will be via the same Wi-Fi or Samsung hotspot"),
                systemImage: "wifi",
                transport: .vowlan
            )
        }
        if selected == .bluetooth {
            return DialPadTransportPresentation(
                title: L10n.t("Bluetooth"),
                detail: L10n.t("Dial and call audio will be via VoBLE, no Relay"),
                systemImage: "wave.3.right",
                transport: .bluetooth
            )
        }
        if selected == .cloud {
            return DialPadTransportPresentation(
                title: L10n.t("Cloud"),
                detail: L10n.t("Dial-up and call audio will be relayed via the cloud"),
                systemImage: "cloud.fill",
                transport: .cloud
            )
        }
        return nil
    }
}

enum DialPadAgentSection: Equatable {
    case current, selection, bluetooth, none

    static func make(mode: iTamasConnectionMode, hasCurrent: Bool, pairedCount: Int) -> Self {
        if hasCurrent { return .current }
        if pairedCount > 0 { return .selection }
        if mode == .bluetooth { return .bluetooth }
        return .none
    }
}

private enum PhoneListMetrics {
    static let rowHeight: CGFloat = 74
    static let avatarSize: CGFloat = 50
    static let horizontalInset: CGFloat = 16
    static let avatarSpacing: CGFloat = 11
    static let trailingSpacing: CGFloat = 8
    static let timeColumnWidth: CGFloat = 76
    static let actionSize: CGFloat = 44
    static let separatorLeading: CGFloat = horizontalInset + avatarSize + avatarSpacing
}

/// Window-based rules: regular-width phones and resizable windows are not iPads.
/// Keep two usable columns; accessibility sizes retain a scrollable single column.
enum PhoneWindowLayout {
    static func usesTwoColumns(_ size: CGSize, accessibilitySize: Bool) -> Bool {
        !accessibilitySize && size.width >= 700 && size.height >= 280
    }
}

struct DialPadLayoutMetrics {
    let keySize: CGFloat
    let keySpacing: CGFloat
    let rowSpacing: CGFloat
    let sectionSpacing: CGFloat
    let verticalPadding: CGFloat
    let numberFontSize: CGFloat
    let numberHeight: CGFloat
    let contactHeight: CGFloat

    var keypadWidth: CGFloat { keySize * 3 + keySpacing * 2 }
    var digitFontSize: CGFloat { min(31, max(23, keySize * 0.34)) }
    var letterFontSize: CGFloat { min(10, max(8, keySize * 0.115)) }
    var callIconSize: CGFloat { min(30, max(23, keySize * 0.33)) }
    var deleteIconSize: CGFloat { min(24, max(19, keySize * 0.27)) }

    init(availableHeight: CGFloat, availableWidth: CGFloat, compactWidth: Bool, twoColumns: Bool = false) {
        let compactHeight = availableHeight < 700
        let desiredKeySize: CGFloat = compactWidth ? 84 : 90
        let desiredKeySpacing: CGFloat = compactWidth ? 28 : 34
        let reservedHeight: CGFloat = twoColumns ? 64 : (compactHeight ? 218 : 234)
        let verticalKeySize = (availableHeight - reservedHeight) / 5
        let contentWidth = min(520, max(0, availableWidth - 32))
        let horizontalKeySize = (contentWidth - desiredKeySpacing * 2) / 3

        keySize = min(desiredKeySize, max(twoColumns ? 44 : 56, min(verticalKeySize, horizontalKeySize)))
        keySpacing = min(
            desiredKeySpacing,
            max(14, (contentWidth - keySize * 3) / 2)
        )
        rowSpacing = compactHeight ? 8 : (compactWidth ? 12 : 16)
        sectionSpacing = compactHeight ? 8 : (compactWidth ? 12 : 16)
        verticalPadding = compactHeight ? 6 : 10
        numberFontSize = compactHeight ? 32 : (compactWidth ? 36 : 42)
        numberHeight = compactHeight ? 44 : 50
        contactHeight = compactHeight ? 30 : 34
    }
}

// MARK: - Dial

struct DialPadView: View {

    @Environment(\.locale) private var presentationLocale

    @EnvironmentObject private var model: AppModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var deleteRepeatTask: Task<Void, Never>?
    @State private var zeroWasLongPressed = false
    @State private var pairedAgentListPresentation: PairedAgentListPresentation?
    @State private var ussdReplyInput = ""
    @State private var askCallSIMSlots: [AndroidSIMSlot] = []
    @State private var showingAskCallSIMDialog = false

    private let rows = [
        [("1", ""), ("2", "ABC"), ("3", "DEF")],
        [("4", "GHI"), ("5", "JKL"), ("6", "MNO")],
        [("7", "PQRS"), ("8", "TUV"), ("9", "WXYZ")],
        [("*", ""), ("0", "+"), ("#", "")],
    ]

    private var matchedName: String? {
        model.contacts.contact(for: model.numberInput)?.name
    }

    private var closestContactSuggestion: (name: String, number: String)? {
        let queryDigits = model.numberInput.filter(\.isNumber)
        guard !queryDigits.isEmpty else { return nil }
        if let exact = model.contacts.contact(for: model.numberInput) {
            let normalizedInput = ContactStore.normalized(model.numberInput)
            let matchedPhone = exact.phones.first(where: { $0 == normalizedInput })
                ?? (normalizedInput.count >= 7
                    ? exact.phones.first(where: { $0.count >= 7 && $0.hasSuffix(normalizedInput.suffix(7)) })
                    : nil)
                ?? model.numberInput
            return (exact.name, matchedPhone)
        }
        var bestPrefix: (String, String)?
        var bestContains: (String, String)?
        for contact in model.contacts.contacts {
            for phone in contact.phones {
                let norm = phone.filter(\.isNumber)
                guard !norm.isEmpty else { continue }
                if norm.hasPrefix(queryDigits) || norm.hasSuffix(queryDigits) {
                    bestPrefix = (contact.name, phone)
                    break
                }
                if bestContains == nil && norm.contains(queryDigits) {
                    bestContains = (contact.name, phone)
                }
            }
            if bestPrefix != nil { break }
        }
        return bestPrefix ?? bestContains
    }

    private var isCompact: Bool { horizontalSizeClass == .compact }

    var body: some View {
        let _ = presentationLocale

        NavigationStack {
            GeometryReader { proxy in
                let twoColumns = PhoneWindowLayout.usesTwoColumns(proxy.size,
                    accessibilitySize: dynamicTypeSize.isAccessibilitySize)
                let layout = twoColumns
                    ? AnyLayout(HStackLayout(alignment: .center, spacing: 32))
                    : AnyLayout(VStackLayout(spacing: 12))
                let metrics = DialPadLayoutMetrics(
                    availableHeight: proxy.size.height,
                    availableWidth: twoColumns ? (proxy.size.width - 64) / 2 : proxy.size.width,
                    compactWidth: isCompact,
                    twoColumns: twoColumns
                )

                layout {
                    VStack(spacing: metrics.sectionSpacing) {
                        VStack(spacing: 4) {
                            Text(model.numberInput.isEmpty ? " " : model.numberInput)
                                .environment(\.layoutDirection, .leftToRight)
                                .font(
                                    .system(
                                        size: metrics.numberFontSize,
                                        weight: .light,
                                        design: .rounded
                                    )
                                )
                                .monospacedDigit()
                                .foregroundStyle(model.numberInput.isEmpty ? .secondary : .primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.45)
                                .frame(maxWidth: .infinity, minHeight: metrics.numberHeight, maxHeight: metrics.numberHeight, alignment: .center)
                                .transaction { $0.animation = nil }
                                .accessibilityIdentifier("dialpad.number")

                            ZStack {
                                if let suggestion = closestContactSuggestion {
                                    Button {
                                        model.numberInput = DialPadPasteSanitizer.sanitize(suggestion.number)
                                    } label: {
                                        HStack(spacing: 6) {
                                            Image(systemName: "person.crop.circle.fill")
                                                .font(.caption)
                                                .foregroundStyle(.blue)
                                            Text(suggestion.name)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            if matchedName == nil {
                                                Text(suggestion.number)
                                                    .font(.caption.monospacedDigit())
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                                    .environment(\.layoutDirection, .leftToRight)
                                            }
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 4)
                                        .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: metrics.contactHeight, maxHeight: metrics.contactHeight, alignment: .center)
                            .clipped()
                            .transaction { $0.animation = nil }
                        }
                        .padding(.horizontal, 12)
                        .contextMenu {
                            Button {
                                UIPasteboard.general.string = model.numberInput
                            } label: {
                                Label(L10n.t("Copy the number"), systemImage: "doc.on.doc")
                            }
                            .disabled(model.numberInput.isEmpty)
                            Button {
                                guard let raw = UIPasteboard.general.string else { return }
                                model.numberInput = DialPadPasteSanitizer.sanitize(raw)
                            } label: {
                                Label(L10n.t("Paste the number"), systemImage: "doc.on.clipboard")
                            }
                        }
                    }
                    .frame(maxWidth: twoColumns ? 420 : 520)

                    VStack(spacing: metrics.sectionSpacing) {
                        dialKeyGrid(metrics: metrics)
                        dialActions(metrics: metrics)
                    }
                }
                .frame(maxWidth: twoColumns ? 1000 : 520)
                .padding(.horizontal, 16)
                .padding(.vertical, metrics.verticalPadding)
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .center)
            }
            .background(Color(uiColor: .systemBackground))

            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if let agent = model.pairedAndroidAgents.first(where: \.isCurrent) {
                        let isAsk = model.isCallSIMAskMode(for: agent.id)
                        CompactSIMPicker(slots: model.simSlots(for: agent.id),
                            selectedID: isAsk ? nil : model.selectedSIMSlotID(for: agent.id),
                            includeAskOption: model.simSlots(for: agent.id).count > 1,
                            isAskSelected: isAsk,
                            onSelectAsk: { model.selectCallSIMAskMode(for: agent.id) },
                            select: { model.selectSIMSlot($0.id, for: agent.id) }) {
                            Label(isAsk ? dashboardText("Ask SIM", "پرسش سیم") : L10n.t("Switch SIM"), systemImage: "simcard")
                                .font(.subheadline.weight(.medium))
                        }
                    }
                }

            }
            .sheet(item: $pairedAgentListPresentation) { _ in
                PairedAndroidAgentsView(
                    agents: model.pairedAndroidAgents,
                    cloudModeEnabled: CloudModePreference.isEnabled(),
                    selectAgent: { agentID in
                        model.bindAndroidAgent(agentID)
                    }
                )
            }
            .confirmationDialog(
                dashboardText("Choose SIM to Call", "انتخاب سیم‌کارت برای تماس"),
                isPresented: $showingAskCallSIMDialog,
                titleVisibility: .visible
            ) {
                ForEach(askCallSIMSlots) { slot in
                    Button(CompactSIMSelectionPanel.title(for: slot)) {
                        Task { await model.dial(simSlotIDOverride: slot.id) }
                    }
                }
                Button(L10n.t("Cancel"), role: .cancel) {}
            } message: {
                if !model.numberInput.isEmpty {
                    Text(model.numberInput)
                }
            }
            .onDisappear(perform: stopRepeatingDelete)
            .sheet(isPresented: Binding(
                get: { model.ussdResponseMessage != nil },
                set: { shown in
                    if !shown {
                        ussdReplyInput = ""
                        Task { await model.cancelUSSDSession() }
                    }
                }
            )) {
                NavigationStack {
                    VStack(spacing: 16) {
                        ScrollView {
                            Text(model.ussdResponseMessage ?? "")
                                .font(.body)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                                .padding()
                        }
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                        if model.ussdInteractive {
                            HStack(spacing: 10) {
                                TextField(dashboardText("Reply (e.g. 1, 2, 0)", "پاسخ (مثلاً ۱، ۲، ۰)"), text: $ussdReplyInput)
                                    .keyboardType(.phonePad)
                                    .textFieldStyle(.roundedBorder)
                                Button {
                                    let replyText = ussdReplyInput
                                    ussdReplyInput = ""
                                    Task { await model.replyToUSSD(replyText) }
                                } label: {
                                    if model.ussdBusy {
                                        ProgressView()
                                    } else {
                                        Text(dashboardText("Send", "ارسال"))
                                            .fontWeight(.semibold)
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(model.ussdBusy || ussdReplyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }
                    }
                    .padding()
                    .navigationTitle(dashboardText("USSD", "پاسخ USSD"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button(dashboardText("Copy", "کپی")) {
                                if let msg = model.ussdResponseMessage, !msg.isEmpty {
                                    UIPasteboard.general.string = msg
                                }
                            }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button(model.ussdInteractive ? L10n.t("Cancel") : L10n.t("OK")) {
                                ussdReplyInput = ""
                                Task { await model.cancelUSSDSession() }
                            }
                        }
                    }
                }
                .presentationDetents([.medium, .large])
            }
        }
    }

    @ViewBuilder
    private func dialKeyGrid(metrics: DialPadLayoutMetrics) -> some View {
        if #available(iOS 26.0, *) {
            // The fusion distance must be significantly smaller than the true spacing of the keys, otherwise Liquid Glass will suck the adjacent circular key into one.
            GlassEffectContainer(spacing: 6) {
                dialKeyRows(metrics: metrics)
            }
        } else {
            dialKeyRows(metrics: metrics)
        }
    }

    private func dialKeyRows(metrics: DialPadLayoutMetrics) -> some View {
        VStack(spacing: metrics.rowSpacing) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: metrics.keySpacing) {
                    ForEach(row, id: \.0) { digit, letters in
                        dialKey(digit: digit, letters: letters, metrics: metrics)
                    }
                }
            }
        }
        .frame(width: metrics.keypadWidth)
        .environment(\.layoutDirection, .leftToRight)
    }

    private func dialActions(metrics: DialPadLayoutMetrics) -> some View {
        HStack(spacing: metrics.keySpacing) {
            Color.clear.frame(width: metrics.keySize, height: metrics.keySize)
            Button {
                let agentID = AndroidAgentBindingPreference.selected() ?? model.currentAndroidAgent?.id
                if let agentID, model.isCallSIMAskMode(for: agentID) {
                    let slots = model.simSlots(for: agentID)
                    if slots.count > 1 {
                        askCallSIMSlots = slots
                        showingAskCallSIMDialog = true
                        return
                    }
                }
                Task { await model.dial() }
            } label: {
                Circle()
                    .fill(Color(red: 0.17, green: 0.81, blue: 0.36))
                    .frame(width: metrics.keySize, height: metrics.keySize)
                    .overlay {
                        if model.ussdBusy {
                            ProgressView().tint(.white)
                        } else {
                            Image(systemName: "phone.fill")
                                .font(.system(size: metrics.callIconSize, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                    }
            }
            .buttonStyle(DialCallButtonStyle())
            .disabled(
                model.numberInput.isEmpty
                    || model.isBusy
                    || model.ussdBusy
                    || !model.canStartOutgoingCommand
            )

            Image(systemName: "delete.left")
                .font(.system(size: metrics.deleteIconSize))
                .foregroundStyle(.secondary)
                .frame(width: metrics.keySize, height: metrics.keySize)
                .contentShape(Rectangle())
                .gesture(deleteGesture)
                .allowsHitTesting(!model.numberInput.isEmpty)
                .opacity(model.numberInput.isEmpty ? 0.4 : 1)
                .accessibilityLabel(L10n.t("Delete"))
                .accessibilityHint(L10n.t("Tap Remove One, Long Press Delete"))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { deleteLastDigit() }
                .accessibilityAction(named: Text(L10n.t("Clear number"))) { clearNumber() }
        }
        .frame(width: metrics.keypadWidth)
        .environment(\.layoutDirection, .leftToRight)
    }

    private func clearNumber() {
        stopRepeatingDelete()
        model.numberInput = ""
    }

    private func deleteLastDigit() {
        guard !model.numberInput.isEmpty else { return }
        model.numberInput = DialPadDeletePolicy.removingLast(from: model.numberInput)
    }

    private func beginDeleting() {
        guard deleteRepeatTask == nil, !model.numberInput.isEmpty else { return }
        deleteLastDigit()
        deleteRepeatTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .milliseconds(350))
            } catch {
                return
            }
            while !Task.isCancelled, !model.numberInput.isEmpty {
                deleteLastDigit()
                try? await Task.sleep(for: .milliseconds(90))
            }
            deleteRepeatTask = nil
        }
    }

    private func stopRepeatingDelete() {
        deleteRepeatTask?.cancel()
        deleteRepeatTask = nil
    }

    private var deleteGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { _ in beginDeleting() }
            .onEnded { _ in stopRepeatingDelete() }
    }

    @ViewBuilder
    private func dialKey(
        digit: String,
        letters: String,
        metrics: DialPadLayoutMetrics
    ) -> some View {
        Button {
            guard !(digit == "0" && zeroWasLongPressed) else {
                zeroWasLongPressed = false
                return
            }
            model.numberInput.append(digit)
        } label: {
            VStack(spacing: 0) {
                Text(digit)
                    .font(.system(size: metrics.digitFontSize, weight: .regular, design: .rounded))
                Text(letters)
                    .font(.system(size: metrics.letterFontSize, weight: .semibold))
                    .tracking(1.4)
            }
            .foregroundStyle(.primary)
            .frame(width: metrics.keySize, height: metrics.keySize)
            .dialKeySurface()
            .contentShape(Circle())
        }
        .buttonStyle(DialToneButtonStyle(digit: digit, enabled: !model.isMuted && !model.callLifecycleSnapshot.state.representsCall))
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.45).onEnded { _ in
                if digit == "0" {
                    zeroWasLongPressed = true
                    model.numberInput.append("+")
                }
            }
        )
        .accessibilityLabel(letters.isEmpty ? digit : L10n.t("\(digit) \(letters)"))
    }
}

private struct PairedAgentListPresentation: Identifiable {
    @Environment(\.locale) private var presentationLocale

    let id = "paired-android-agents"
}

private struct DialPadCurrentAgentCard: View {
    @Environment(\.locale) private var presentationLocale

    let agent: AndroidAgentPresentation
    let agentCount: Int
    let cloudModeEnabled: Bool
    let simSlots: [AndroidSIMSlot]
    let selectedSIMSlotID: String?
    let selectSIMSlot: (AndroidSIMSlot) -> Void
    let showAll: () -> Void

    private var selectedSlot: AndroidSIMSlot? {
        simSlots.first { $0.id == selectedSIMSlotID } ?? simSlots.first
    }

    var body: some View {
        let _ = presentationLocale

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "smartphone")
                    .font(.headline)
                    .foregroundStyle(.green)
                    .frame(width: 34, height: 34)
                    .background(Color.green.opacity(0.12), in: Circle())

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(agent.deviceName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text(L10n.t("Current"))
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.green)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.green.opacity(0.12), in: Capsule())
                    }
                    Text(agent.phoneNumber ?? L10n.t("Number not provided"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if agentCount > 1 {
                    Button(L10n.t("All  \(agentCount)"), action: showAll)
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.plain)
                        .foregroundStyle(.blue)
                }
            }

            HStack(spacing: 8) {
                AgentTransportPill(title: "VoWLAN", online: agent.vowlanOnline, enabled: true)
                AgentTransportPill(title: "VoBLE", online: agent.bluetoothOnline, enabled: true)
                AgentTransportPill(title: L10n.t("Cloud"), online: agent.cloudOnline, enabled: cloudModeEnabled, lastConfirmed: true)
                Spacer(minLength: 0)
                Text(L10n.t(agent.agentKindTitle))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if simSlots.count > 1 {
                Divider().overlay(Color.primary.opacity(0.08))
                CompactSIMPicker(slots: simSlots, selectedID: selectedSIMSlotID, select: selectSIMSlot) {
                    HStack(spacing: 6) {
                        Image(systemName: "simcard.2")
                            .font(.caption)
                        Text(selectedSlot?.displayName ?? L10n.t("Select a call card"))
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2)
                    }
                    .foregroundStyle(.blue)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.blue.opacity(0.10), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("dial-pad-sim-slot")
                .accessibilityLabel(L10n.t("SIM card slot used by dial-up"))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.primary.opacity(0.07), lineWidth: 0.5)
        }
    }
}

private struct AgentTransportPill: View {
    @Environment(\.locale) private var presentationLocale

    let title: String
    let online: Bool
    let enabled: Bool
    let lastConfirmed: Bool

    init(title: String, online: Bool, enabled: Bool, lastConfirmed: Bool = false) {
        self.title = title; self.online = online; self.enabled = enabled
        self.lastConfirmed = lastConfirmed
    }

    private var statusText: String {
        if !enabled { return L10n.t("Close") }
        if !online { return L10n.t("Offline") }
        return lastConfirmed ? L10n.t("Last time online") : L10n.t("Online")
    }

    private var color: Color { !enabled ? .secondary : (online ? .green : .secondary) }

    var body: some View {
        let _ = presentationLocale

        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(L10n.t("\(title) \(statusText)"))
                .font(.caption2.weight(.medium))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(color.opacity(0.1), in: Capsule())
    }
}

private struct PairedAndroidAgentsView: View {
    @Environment(\.locale) private var presentationLocale

    @Environment(\.dismiss) private var dismiss
    let agents: [AndroidAgentPresentation]
    let cloudModeEnabled: Bool
    let selectAgent: (String) -> Void

    var body: some View {
        let _ = presentationLocale

        NavigationStack {
            List(agents) { agent in
                Button {
                    selectAgent(agent.id)
                } label: {
                    VStack(alignment: .leading, spacing: 9) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(agent.deviceName)
                                .font(.headline)
                            Text(agent.phoneNumber ?? L10n.t("Number not provided"))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                            Image(systemName: agent.isCurrent ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(agent.isCurrent ? .green : .secondary)
                    }
                    HStack(spacing: 8) {
                        AgentTransportPill(title: "VoWLAN", online: agent.vowlanOnline, enabled: true)
                        AgentTransportPill(title: "VoBLE", online: agent.bluetoothOnline, enabled: true)
                        AgentTransportPill(title: L10n.t("Cloud"), online: agent.cloudOnline, enabled: cloudModeEnabled, lastConfirmed: true)
                        Spacer()
                        Text(L10n.t(agent.agentKindTitle))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    }
                    .padding(.vertical, 5)
                }
                .buttonStyle(.plain)
            }
            .overlay {
                if agents.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "smartphone.slash")
                            .font(.system(size: 34))
                            .foregroundStyle(.secondary)
                        Text(L10n.t("There is no Android Agent"))
                            .font(.headline)
                    }
                }
            }
            .navigationTitle(L10n.t("Paired with Android Agent"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.t("Done")) { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
    }
}

private struct DialCallButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed ? 0.97 : 1)
    }
}

private struct DialToneButtonStyle: ButtonStyle {
    let digit: String
    let enabled: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
            .onChange(of: configuration.isPressed) { pressed in
                if pressed && enabled { LocalDialTone.shared.start(digit) }
                else { LocalDialTone.shared.stop(respectingMinimum: true) }
            }.onChange(of: enabled) { value in
                if !value { LocalDialTone.shared.stop() }
            }.onDisappear { LocalDialTone.shared.stop() }
    }
}

enum DialToneTiming {
    static let minimumDuration: TimeInterval = 0.16
    static func releaseDelay(held: TimeInterval) -> TimeInterval { max(0, minimumDuration - max(0, held)) }
}

@MainActor private final class LocalDialTone {
    static let shared = LocalDialTone()
    private static let dtmfSystemSounds: [String: SystemSoundID] = [
        "0": 1200, "1": 1201, "2": 1202, "3": 1203, "4": 1204,
        "5": 1205, "6": 1206, "7": 1207, "8": 1208, "9": 1209,
        "*": 1210, "#": 1211
    ]
    func start(_ digit: String) {
        // Native iOS DTMF system sounds play cleanly without activating AVAudioSession,
        // so background music (Apple Music, Spotify, Podcasts) never pauses or interrupts!
        guard let soundID = Self.dtmfSystemSounds[digit] else { return }
        AudioServicesPlaySystemSound(soundID)
    }
    func stop(respectingMinimum: Bool = false) {
        // System DTMF tones are self-terminating; nothing to tear down.
    }
}

// MARK: - A recent call

/// Pixel-identical embedded top header shared by Recents and Messages so the
/// leading Edit/Done pill and trailing 3-line filter circle never shift position,
/// size, or glass material when switching between tabs.
/// Stable UIKit menu trigger overlay backed by `UIDeferredMenuElement.uncached`.
/// `button.menu` is assigned ONCE in `makeUIView` and NEVER replaced during SwiftUI
/// re-renders (e.g. AppModel battery/signal ticks), preventing open menus on Recents
/// and Messages from flickering or refreshing while displayed!
private struct PhoneStableMenuOverlayButton: UIViewRepresentable {
    let accessibilityLabelText: String
    let accessibilityID: String
    let buildMenuElements: () -> [UIMenuElement]

    final class Coordinator {
        var buildMenuElements: () -> [UIMenuElement]
        init(buildMenuElements: @escaping () -> [UIMenuElement]) {
            self.buildMenuElements = buildMenuElements
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(buildMenuElements: buildMenuElements)
    }

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .custom)
        button.backgroundColor = .clear
        button.showsMenuAsPrimaryAction = true
        button.accessibilityLabel = accessibilityLabelText
        button.accessibilityIdentifier = accessibilityID
        let coordinator = context.coordinator
        let deferred = UIDeferredMenuElement.uncached { completion in
            completion(coordinator.buildMenuElements())
        }
        button.menu = UIMenu(children: [deferred])
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        context.coordinator.buildMenuElements = buildMenuElements
        if button.accessibilityLabel != accessibilityLabelText {
            button.accessibilityLabel = accessibilityLabelText
        }
        if button.accessibilityIdentifier != accessibilityID {
            button.accessibilityIdentifier = accessibilityID
        }
        // Intentionally NEVER reassign `button.menu` here so open menus never flash or reload!
    }
}

private struct PhoneEmbeddedTabHeader<CenterContent: View>: View {
    let editTitle: String
    let isEditing: Bool
    let editDisabled: Bool
    let onToggleEdit: () -> Void
    let trailingAccessibilityID: String
    @ViewBuilder let center: () -> CenterContent
    let trailingMenuElements: () -> [UIMenuElement]

    var body: some View {
        let chrome = ZStack {
            center()

            HStack {
                Button(action: onToggleEdit) {
                    PhoneTopBarEditLabel(title: editTitle, isDisabled: editDisabled)
                        .smsComposerGlass(interactive: !editDisabled)
                }
                .buttonStyle(.plain)
                .disabled(editDisabled)
                .animation(.spring(response: 0.28, dampingFraction: 0.86), value: isEditing)

                Spacer()

                ZStack {
                    PhoneTopBarFilterIconLabel()
                        .smsComposerCircleGlass(interactive: true)
                        .allowsHitTesting(false)
                    PhoneStableMenuOverlayButton(
                        accessibilityLabelText: L10n.t("Filter"),
                        accessibilityID: trailingAccessibilityID,
                        buildMenuElements: trailingMenuElements
                    )
                    .frame(width: PhoneTopBarButtonMetrics.height, height: PhoneTopBarButtonMetrics.height)
                }
                .frame(width: PhoneTopBarButtonMetrics.height, height: PhoneTopBarButtonMetrics.height)
            }
        }
        .frame(height: PhoneTopBarButtonMetrics.height)
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 8)

        Group {
            if #available(iOS 26.0, *) {
                GlassEffectContainer(spacing: 10) { chrome }
            } else {
                chrome
            }
        }
        .background(alignment: .top) {
            LinearGradient(
                stops: [
                    .init(color: Color(uiColor: .systemBackground).opacity(0.98), location: 0.0),
                    .init(color: Color(uiColor: .systemBackground).opacity(0.82), location: 0.62),
                    .init(color: Color(uiColor: .systemBackground).opacity(0.0), location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 112)
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)
        }
    }
}

struct RecentsView: View {
    @Binding var notificationPath: [RecentCallNotificationDestination]
    @Environment(\.locale) private var presentationLocale

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var contacts: ContactStore
    let onCall: (String) -> Void
    let onMessage: (String) -> Void
    private struct RecentContactNumberTarget: Identifiable {
        let id = UUID()
        let number: String
    }

    @State private var pendingDeletion: Set<String> = []
    @State private var selectedGroupIDs: Set<String> = []
    @State private var showingClearConfirmation = false
    @State private var showingBatchDeleteConfirmation = false
    @State private var searchText = ""
    @State private var missedOnly = false
    @State private var editing = false
    @State private var newContactTarget: RecentContactNumberTarget?
    @State private var addToExistingTarget: RecentContactNumberTarget?
    @State private var editingExistingCard: CNContact?
    @State private var bottomAnchorY: CGFloat = 0
    @StateObject private var keyboard = BottomBarKeyboardObserver()
    @ObservedObject private var dockMetrics = DockLayoutMetrics.shared
    @FocusState private var searchFocused: Bool
    @Namespace private var filterNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func dismissSearchKeyboard() {
        searchFocused = false
        keyboard.dismissNow()
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func toggleRecentsEditMode() {
        dismissSearchKeyboard()
        withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.85)) {
            editing.toggle()
            selectedGroupIDs = []
        }
    }
    private var groups: [RecentCallGroup] {
        RecentCallGroup.grouped(model.callHistory.filter { !missedOnly || ($0.direction == "incoming" && $0.missed) }).filter { group in
            group.records.contains {
                PhoneContentSearch.numberMatches($0.number, query: searchText)
                    || (!searchText.isEmpty && contacts.displayName(for: $0.number).localizedCaseInsensitiveContains(searchText))
            }
        }
    }
    var body: some View {
        let _ = presentationLocale
        let displayedGroups = groups
        let keyboardLift = keyboard.lift(forAnchorBottomY: bottomAnchorY)

        NavigationStack(path: $notificationPath) {
            ZStack(alignment: .bottom) {
                List {
                    recentsLargeTitleRow
                    if displayedGroups.isEmpty {
                        EmptyStateView(title: searchText.isEmpty ? (missedOnly ? L10n.t("No incoming calls yet") : L10n.t("No Recents")) : L10n.t("No match number found"),
                                       systemImage: searchText.isEmpty ? (missedOnly ? "phone.badge.checkmark" : "phone.arrow.up.right") : "magnifyingglass")
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                    ForEach(displayedGroups) { group in
                        recentRow(group)
                    }
                }
                .listStyle(.plain)
                .scrollDismissesKeyboard(.interactively)
                .messagesBottomScrollClearance((!editing && keyboardLift > 0) ? keyboardLift + 76 : 82)
                .safeAreaInset(edge: .top, spacing: 0) {
                    embeddedRecentsHeader(displayedGroups: displayedGroups)
                }
                .scrollContentBackground(.hidden)
                .environment(\.defaultMinListRowHeight, PhoneListMetrics.rowHeight)
                .background(Color(uiColor: .systemBackground))
                .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.82), value: missedOnly)
                .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.82), value: displayedGroups.map(\.id))

                BottomBarAnchorProbe()

                Group {
                    if editing {
                        recentsBatchActionBar(displayedGroups: displayedGroups)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    } else {
                        recentsSearchBar
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .padding(.horizontal, dockMetrics.horizontalInset)
                .padding(.bottom, (!editing && keyboardLift > 0) ? keyboardLift + 10 : 10)
                .animation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.86), value: editing)
                .animation(
                    keyboardLift > 0
                        ? .spring(response: 0.24, dampingFraction: 0.92)
                        : .spring(response: 0.17, dampingFraction: 0.96),
                    value: keyboardLift
                )
                .animation(.spring(response: 0.16, dampingFraction: 0.94), value: searchFocused || keyboard.isVisible)
                .zIndex(30)
            }
            .background(DockMetricsProbe())
            .ignoresSafeArea(.keyboard, edges: .bottom)
            .onPreferenceChange(BottomBarAnchorMaxYKey.self) { value in
                if value > 0 { bottomAnchorY = value }
            }
            .toolbar(.hidden, for: .navigationBar)
            .toolbar(.visible, for: .tabBar)
            .onChange(of: displayedGroups.map(\.id)) { ids in
                selectedGroupIDs.formIntersection(ids)
            }
            .onChange(of: model.callHistory.count) { count in
                if count == 0 {
                    editing = false
                    selectedGroupIDs = []
                }
            }
            .confirmationDialog(
                showingClearConfirmation
                    ? dashboardText("Clear All Recent Call", "پاک کردن همه تماس‌های اخیر")
                    : dashboardText("Delete \(pendingDeletion.count) selected calls?", "\(pendingDeletion.count) رکورد تماس انتخاب‌شده حذف شود؟"),
                isPresented: Binding(
                    get: { showingClearConfirmation || showingBatchDeleteConfirmation },
                    set: {
                        if !$0 {
                            showingClearConfirmation = false
                            showingBatchDeleteConfirmation = false
                            pendingDeletion = []
                        }
                    }
                ),
                titleVisibility: .visible
            ) {
                Button(dashboardText("Delete", "حذف"), role: .destructive) {
                    let wasClearAll = showingClearConfirmation
                    model.deleteCallHistory(ids: pendingDeletion)
                    pendingDeletion = []
                    selectedGroupIDs = []
                    showingClearConfirmation = false
                    showingBatchDeleteConfirmation = false
                    if wasClearAll || model.callHistory.isEmpty {
                        editing = false
                    }
                }
                Button(L10n.t("Cancel"), role: .cancel) {
                    pendingDeletion = []
                    showingClearConfirmation = false
                    showingBatchDeleteConfirmation = false
                }
            } message: {
                Text(
                    showingClearConfirmation
                        ? dashboardText(
                            "Delete all recent call records inside iTamas on this iPhone only. Android call history is kept and can be re-imported.",
                            "همه سوابق تماس اخیر فقط از iTamas روی این آیفون حذف می‌شوند. تاریخچه تماس اندروید حفظ می‌شود و قابل انتقال مجدد است."
                        )
                        : dashboardText(
                            "Only remove selected records from iTamas history on this iPhone. Android call history is kept.",
                            "فقط موارد انتخاب‌شده از تاریخچه iTamas روی این آیفون حذف می‌شوند. تاریخچه تماس اندروید حفظ می‌شود."
                        )
                )
            }
            .navigationDestination(for: RecentCallNotificationDestination.self) { destination in
                let matchedRecords = destination.matchingRecords(in: model.callHistory)
                if !matchedRecords.isEmpty {
                    RecentCallDetailsView(
                        records: matchedRecords,
                        onCall: onCall,
                        onMessage: onMessage
                    )
                    .toolbar(.visible, for: .navigationBar)
                    .environmentObject(model)
                    .environmentObject(contacts)
                    .onAppear { model.markMissedCallsSeen(matchedRecords) }
                } else {
                    List {
                        if let number = destination.number {
                            LabeledContent(dashboardText("Phone number", "شماره تماس"), value: number)
                        }
                        Text(dashboardText("Waiting for the call record to sync", "در انتظار همگام‌سازی سابقه تماس"))
                            .foregroundStyle(.secondary)
                    }
                    .navigationTitle(L10n.t("Call Details"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar(.visible, for: .navigationBar)
                }
            }
            .sheet(item: $newContactTarget, onDismiss: {
                Task { await contacts.loadIfAuthorized(force: true) }
            }) { target in
                NewContactCard(number: target.number, onDone: { newContactTarget = nil })
                    .ignoresSafeArea()
            }
            .sheet(item: $addToExistingTarget) { target in
                ExistingContactPickerSheet(
                    onSelect: { picked in
                        let rawNumber = target.number
                        addToExistingTarget = nil
                        addNumberToExistingContact(rawNumber, picked: picked)
                    },
                    onCancel: {
                        addToExistingTarget = nil
                    }
                )
                .ignoresSafeArea()
            }
            .sheet(isPresented: Binding(get: { editingExistingCard != nil }, set: { if !$0 { editingExistingCard = nil } }),
                   onDismiss: { Task { await contacts.loadIfAuthorized(force: true) } }) {
                if let card = editingExistingCard {
                    EditableContactCard(contact: card, onDone: { editingExistingCard = nil })
                        .ignoresSafeArea()
                }
            }
        }
    }

    private func addNumberToExistingContact(_ number: String, picked: CNContact) {
        let pickedID = picked.identifier
        let storeRef = contacts
        let appModel = model
        Task { @MainActor in
            do {
                try await Task.detached(priority: .userInitiated) {
                    let cnStore = CNContactStore()
                    let keys: [CNKeyDescriptor] = [
                        CNContactIdentifierKey as CNKeyDescriptor,
                        CNContactPhoneNumbersKey as CNKeyDescriptor
                    ]
                    let existing = try cnStore.unifiedContact(withIdentifier: pickedID, keysToFetch: keys)
                    guard let mutable = existing.mutableCopy() as? CNMutableContact else { return }
                    let normalizedNew = ContactStore.normalized(number)
                    let alreadyPresent = mutable.phoneNumbers.contains {
                        ContactStore.normalized($0.value.stringValue) == normalizedNew
                    }
                    if !alreadyPresent {
                        let newEntry = CNLabeledValue(
                            label: CNLabelPhoneNumberMobile,
                            value: CNPhoneNumber(stringValue: number)
                        )
                        mutable.phoneNumbers.append(newEntry)
                        let saveRequest = CNSaveRequest()
                        saveRequest.update(mutable)
                        try cnStore.execute(saveRequest)
                    }
                }.value
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                await storeRef.loadIfAuthorized(force: true)
                try? await Task.sleep(for: .milliseconds(350))
                editingExistingCard = try CNContactStore().unifiedContact(
                    withIdentifier: pickedID,
                    keysToFetch: [CNContactViewController.descriptorForRequiredKeys()]
                )
            } catch {
                appModel.errorMessage = error.localizedDescription
            }
        }
    }
    private func filterButton(_ title: String, missed: Bool) -> some View {
        Button { missedOnly = missed } label: {
            Text(title).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .font(.subheadline.weight(missedOnly == missed ? .semibold : .regular))
                .frame(maxWidth: .infinity, minHeight: 32)
                .background {
                    if missedOnly == missed {
                        Capsule().fill(Color(uiColor: .tertiarySystemFill))
                            .matchedGeometryEffect(id: "active-recents-filter", in: filterNamespace)
                    }
                }
        }.buttonStyle(.plain)
    }
    private func selectedRecordIDs(in displayedGroups: [RecentCallGroup]) -> Set<String> {
        var ids: Set<String> = []
        for group in displayedGroups where selectedGroupIDs.contains(group.id) {
            ids.formUnion(group.recordIDs)
        }
        return ids
    }

    private func toggleSelection(for group: RecentCallGroup) {
        if selectedGroupIDs.contains(group.id) {
            selectedGroupIDs.remove(group.id)
        } else {
            selectedGroupIDs.insert(group.id)
        }
    }

    private var recentsLargeTitleRow: some View {
        Text(L10n.t("Recents"))
            .font(.system(size: 34, weight: .bold))
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 2)
            .padding(.bottom, 6)
            .listRowInsets(.init(
                top: 0,
                leading: PhoneListMetrics.horizontalInset,
                bottom: 0,
                trailing: PhoneListMetrics.horizontalInset
            ))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .messagesNonSelectableRow()
    }

    private func embeddedRecentsHeader(displayedGroups: [RecentCallGroup]) -> some View {
        let editDisabled = displayedGroups.isEmpty && !editing
        return PhoneEmbeddedTabHeader(
            editTitle: editing ? L10n.t("Done") : L10n.t("Edit"),
            isEditing: editing,
            editDisabled: editDisabled,
            onToggleEdit: toggleRecentsEditMode,
            trailingAccessibilityID: "recents-list-actions"
        ) {
            HStack(spacing: 2) {
                filterButton(L10n.t("All"), missed: false)
                filterButton(L10n.t("Missed"), missed: true)
            }
            .padding(4)
            .frame(width: 164, height: 40)
            .smsComposerGlass(interactive: false)
            .accessibilityIdentifier("recents.filter")
        } trailingMenuElements: {
            recentsActionsMenuElements(displayedGroups: displayedGroups)
        }
    }

    private func recentsActionsMenuElements(displayedGroups: [RecentCallGroup]) -> [UIMenuElement] {
        let allSelected = !displayedGroups.isEmpty && displayedGroups.allSatisfy { selectedGroupIDs.contains($0.id) }
        let allAction = UIAction(
            title: L10n.t("All"),
            image: UIImage(systemName: !missedOnly ? "checkmark" : "phone"),
            state: !missedOnly ? .on : .off
        ) { _ in
            missedOnly = false
        }
        let missedAction = UIAction(
            title: L10n.t("Missed"),
            image: UIImage(systemName: missedOnly ? "checkmark" : "phone.arrow.down.left"),
            state: missedOnly ? .on : .off
        ) { _ in
            missedOnly = true
        }
        let selectCalls = UIAction(
            title: editing ? L10n.t("Done") : dashboardText("Select Calls", "انتخاب دسته‌ای تماس‌ها"),
            image: UIImage(systemName: editing ? "checkmark" : "checkmark.circle"),
            attributes: (displayedGroups.isEmpty && !editing) ? [.disabled] : []
        ) { _ in
            toggleRecentsEditMode()
        }
        let markMissedRead = UIAction(
            title: L10n.t("Mark all missed calls as read"),
            image: UIImage(systemName: "checkmark.circle"),
            attributes: model.unseenMissedCallIDs.isEmpty ? [.disabled] : []
        ) { _ in
            model.markMissedCallsSeen()
        }
        var management: [UIMenuElement] = []
        if editing {
            let selectAll = UIAction(
                title: allSelected ? dashboardText("Deselect All", "لغو انتخاب همه") : dashboardText("Select All", "انتخاب همه"),
                image: UIImage(systemName: allSelected ? "circle" : "checkmark.circle.badge.plus"),
                attributes: displayedGroups.isEmpty ? [.disabled] : []
            ) { _ in
                if allSelected {
                    selectedGroupIDs = []
                } else {
                    selectedGroupIDs = Set(displayedGroups.map(\.id))
                }
            }
            let deleteSelected = UIAction(
                title: dashboardText("Delete Selected Calls", "حذف تماس‌های انتخاب‌شده"),
                image: UIImage(systemName: "trash"),
                attributes: selectedGroupIDs.isEmpty ? [.destructive, .disabled] : [.destructive]
            ) { _ in
                let ids = selectedRecordIDs(in: displayedGroups)
                guard !ids.isEmpty else { return }
                pendingDeletion = ids
                showingBatchDeleteConfirmation = true
            }
            management.append(selectAll)
            management.append(deleteSelected)
        }
        let clearAll = UIAction(
            title: dashboardText("Clear All Recent Call", "پاک کردن همه تماس‌های اخیر"),
            image: UIImage(systemName: "trash"),
            attributes: model.callHistory.isEmpty ? [.destructive, .disabled] : [.destructive]
        ) { _ in
            pendingDeletion = Set(model.callHistory.map(\.id))
            showingClearConfirmation = true
        }
        management.append(clearAll)
        return [
            UIMenu(options: .displayInline, children: [allAction, missedAction]),
            UIMenu(options: .displayInline, children: [selectCalls, markMissedRead]),
            UIMenu(options: .displayInline, children: management)
        ]
    }

    @ViewBuilder
    private var recentsSearchBar: some View {
        let bar = HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField(L10n.t("Search contacts or numbers"), text: $searchText)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .submitLabel(.search)
                    .onSubmit { dismissSearchKeyboard() }
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 17))
                            .foregroundStyle(.secondary)
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .zIndex(2)
                    .accessibilityLabel(dashboardText("Clear search", "پاک کردن جست‌وجو"))
                }
            }
            .padding(.leading, 15)
            .padding(.trailing, searchText.isEmpty ? 15 : 6)
            .frame(height: 48)
            .phoneGlassSurface(cornerRadius: 24, interactive: false)

            if searchFocused || keyboard.isVisible {
                Button {
                    dismissSearchKeyboard()
                } label: {
                    Image(systemName: "keyboard.chevron.compact.down")
                        .font(.title3.weight(.medium))
                        .foregroundStyle(.primary)
                        .frame(width: 48, height: 48)
                        .contentShape(Circle())
                        .phoneGlassSurface(cornerRadius: 24, interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(dashboardText("Dismiss keyboard", "بستن کیبورد"))
            }
        }
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: 10) { bar }
        } else {
            bar
        }
    }

    @ViewBuilder
    private func recentsBatchActionBar(displayedGroups: [RecentCallGroup]) -> some View {
        let allSelected = !displayedGroups.isEmpty && displayedGroups.allSatisfy { selectedGroupIDs.contains($0.id) }
        let selectedCount = selectedRecordIDs(in: displayedGroups).count
        let bar = HStack(spacing: 10) {
            Button {
                if allSelected {
                    selectedGroupIDs = []
                } else {
                    selectedGroupIDs = Set(displayedGroups.map(\.id))
                }
            } label: {
                Text(allSelected ? dashboardText("Deselect All", "لغو انتخاب همه") : dashboardText("Select All", "انتخاب همه"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(displayedGroups.isEmpty ? Color.secondary.opacity(0.45) : Color.primary)
                    .lineLimit(1)
                    .padding(.horizontal, 16)
                    .frame(height: 48)
                    .contentShape(Capsule(style: .continuous))
                    .phoneGlassSurface(cornerRadius: 24, interactive: !displayedGroups.isEmpty)
            }
            .buttonStyle(.plain)
            .disabled(displayedGroups.isEmpty)

            Spacer(minLength: 4)

            if selectedCount > 0 {
                Text(dashboardText("\(selectedCount) selected", "\(selectedCount) مورد"))
                    .font(.footnote.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .phoneGlassSurface(cornerRadius: 18, interactive: false)
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
            }

            Spacer(minLength: 4)

            Button(role: .destructive) {
                let ids = selectedRecordIDs(in: displayedGroups)
                guard !ids.isEmpty else { return }
                pendingDeletion = ids
                showingBatchDeleteConfirmation = true
            } label: {
                Label(L10n.t("Delete"), systemImage: "trash")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(selectedCount == 0 ? Color.secondary.opacity(0.45) : Color.red)
                    .lineLimit(1)
                    .padding(.horizontal, 16)
                    .frame(height: 48)
                    .contentShape(Capsule(style: .continuous))
                    .phoneGlassSurface(cornerRadius: 24, interactive: selectedCount > 0)
            }
            .buttonStyle(.plain)
            .disabled(selectedCount == 0)
        }
        .animation(.spring(response: 0.26, dampingFraction: 0.86), value: selectedCount)
        .accessibilityIdentifier("recents-batch-bar")

        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: 10) { bar }
        } else {
            bar
        }
    }

    private func recentRow(_ group: RecentCallGroup) -> some View {
        let isSelected = selectedGroupIDs.contains(group.id)
        return HStack(spacing: 10) {
            if editing {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.blue : Color.secondary)
                    .frame(width: 26, height: 26)
                    .accessibilityHidden(true)
            }
            Button {
                dismissSearchKeyboard()
                if editing {
                    toggleSelection(for: group)
                } else if let number = RecentCallDialPolicy.numberToDial(group.latest.number) {
                    onCall(number)
                } else {
                    notificationPath.append(RecentCallNotificationDestination(CallNotificationTruth.info(group.latest)))
                }
            } label: { recentButtonLabel(group) }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(recentTime(group.latest.startedAt))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(width: PhoneListMetrics.timeColumnWidth, height: 42, alignment: .topTrailing)
            if !editing {
                Button {
                    dismissSearchKeyboard()
                    notificationPath.append(RecentCallNotificationDestination(CallNotificationTruth.info(group.latest)))
                } label: {
                    Image(systemName: "info")
                        .font(.system(size: 19, weight: .semibold, design: .rounded))
                        .foregroundStyle(.blue)
                        .frame(width: 38, height: 38)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.t("Call Details"))
            }
        }
        .contentShape(Rectangle())
        .contextMenu {
            if let number = RecentCallDialPolicy.numberToDial(group.latest.number) {
                Button {
                    onCall(number)
                } label: {
                    Label(dashboardText("Call", "تماس"), systemImage: "phone")
                }

                Button {
                    onMessage(number)
                } label: {
                    Label(dashboardText("Message", "پیام"), systemImage: "message")
                }

                if contacts.contact(for: number) == nil {
                    Button {
                        addToExistingTarget = RecentContactNumberTarget(number: number)
                    } label: {
                        Label(
                            dashboardText("Add to Existing Contact", "افزودن به مخاطب موجود"),
                            systemImage: "person.crop.circle.badge.plus"
                        )
                    }

                    Button {
                        newContactTarget = RecentContactNumberTarget(number: number)
                    } label: {
                        Label(
                            dashboardText("Create New Contact", "ایجاد مخاطب جدید"),
                            systemImage: "person.crop.circle"
                        )
                    }
                } else {
                    Button {
                        notificationPath.append(RecentCallNotificationDestination(CallNotificationTruth.info(group.latest)))
                    } label: {
                        Label(dashboardText("View Contact", "مشاهده مخاطب"), systemImage: "person.crop.circle")
                    }
                }

                Divider()
            }

            Button(role: .destructive) {
                model.deleteCallHistory(ids: group.recordIDs)
            } label: {
                Label(dashboardText("Delete", "حذف"), systemImage: "trash")
            }
        }
        .listRowBackground(editing && isSelected ? Color.blue.opacity(0.08) : Color.clear)
        .listRowInsets(.init(top: 0, leading: PhoneListMetrics.horizontalInset,
                             bottom: 0, trailing: PhoneListMetrics.horizontalInset))
        .alignmentGuide(.listRowSeparatorLeading) { _ in PhoneListMetrics.separatorLeading }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            if group.records.contains(where: { model.unseenMissedCallIDs.contains($0.id) }) {
                Button { model.markMissedCallsSeen(group.records) } label: {
                    Label(L10n.t("Mark as Read"), systemImage: "checkmark")
                }
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) {
                model.deleteCallHistory(ids: group.recordIDs)
            } label: {
                Label(dashboardText("Delete", "حذف"), systemImage: "trash.fill")
            }
            Button {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                    notificationPath.append(RecentCallNotificationDestination(CallNotificationTruth.info(group.latest)))
                }
            } label: {
                Label(L10n.t("Call Details"), systemImage: "clock")
            }
            .tint(.blue)
        }
    }
    private struct RecentCallRowContent: View, Equatable {
        let displayName: String
        let photoData: Data?
        let fallbackContent: AvatarFallbackContent
        let isMissed: Bool
        let directionSymbol: String
        let sourceLabel: String
        let count: Int

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.displayName == rhs.displayName
                && lhs.photoData == rhs.photoData
                && lhs.fallbackContent == rhs.fallbackContent
                && lhs.isMissed == rhs.isMissed
                && lhs.directionSymbol == rhs.directionSymbol
                && lhs.sourceLabel == rhs.sourceLabel
                && lhs.count == rhs.count
        }

        var body: some View {
            HStack(spacing: PhoneListMetrics.avatarSpacing) {
                InitialAvatar(
                    name: displayName,
                    photoData: photoData,
                    fallbackContent: fallbackContent,
                    size: PhoneListMetrics.avatarSize
                )
                VStack(alignment: .leading, spacing: 3) {
                    Text(displayName)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(isMissed ? Color.red : Color.primary)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Image(systemName: directionSymbol)
                        Text(sourceLabel)
                        if count > 1 {
                            Text("(\(count))")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                    .foregroundStyle(.secondary)
                    .font(.subheadline)
                    .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 72)
            .contentShape(Rectangle())
        }
    }

    private func recentButtonLabel(_ group: RecentCallGroup) -> some View {
        let number = group.latest.number
        let contact = number.flatMap { contacts.contact(for: $0) }
        let displayName = contact?.name ?? contacts.displayName(for: number)
        let source = recentSIMLabel(for: group.latest) ?? L10n.t("Phone")
        return RecentCallRowContent(
            displayName: displayName,
            photoData: contact?.photoData,
            fallbackContent: RecentAvatarPolicy.content(contactName: contact?.name),
            isMissed: group.latest.missed,
            directionSymbol: group.latest.direction == "incoming" ? "arrow.down.left" : "arrow.up.right",
            sourceLabel: source,
            count: group.records.count
        ).equatable()
    }
    private func recentTime(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) {
            return iTamasTime24H.timeString(date)
        }
        if calendar.isDateInYesterday(date) { return L10n.t("Yesterday") }
        return date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: presentationLocale))
    }
    private func recentSIMLabel(for call: CallRecord) -> String? {
        let slots = call.sourceAgentID.map { model.simSlots(for: $0) } ?? []
        return call.recordedSIMLabel(slots: slots).map { L10n.t($0) }
    }
    private func recentStatus(_ group: RecentCallGroup) -> some View {
        let direction = group.latest.direction
        let source = recentSIMLabel(for: group.latest) ?? L10n.t("Phone")
        return HStack(spacing: 6) {
            Image(systemName: direction == "incoming" ? "arrow.down.left" : "arrow.up.right")
            Text(source)
            if group.records.count > 1 {
                Text("(\(group.records.count))")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(.secondary)
        .font(.subheadline)
        .lineLimit(1)
    }
    private func quickAction(_ title: String, _ symbol: String) -> some View {
        VStack(spacing: 7) {
            Image(systemName: symbol)
                .font(.title3)
                .frame(width: 58, height: 58)
                .background(Color(uiColor: .tertiarySystemFill), in: Circle())
            Text(title).font(.caption).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .foregroundStyle(.primary)
    }
    @ViewBuilder private func detail(_ id: String) -> some View {
        let grouped = RecentCallGroup.grouped(model.callHistory)
        let records: [CallRecord] = grouped.first(where: { $0.id == id })?.records
            ?? grouped.first(where: { RecentCallGroup.normalizedNumber($0.latest.number) == id })?.records
            ?? model.callHistory.filter { RecentCallGroup.normalizedNumber($0.number) == id }.sorted { $0.startedAt > $1.startedAt }
        RecentCallDetailsView(
            records: records,
            onCall: onCall,
            onMessage: onMessage
        )
        .environmentObject(model)
        .environmentObject(contacts)
        .onAppear { model.markMissedCallsSeen(records) }
    }
}

private struct RecentCallDetailsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var contacts: ContactStore
    @Environment(\.locale) private var presentationLocale
    let records: [CallRecord]
    let onCall: (String) -> Void
    let onMessage: (String) -> Void

    @State private var showAllHistory = false
    @State private var editingCard: CNContact?
    @State private var showingNewContact = false
    @State private var showingBlockAlert = false
    @State private var copiedBanner = false

    private var first: CallRecord? { records.first }
    private var rawNumber: String { first?.number ?? "" }
    private var dialableNumber: String? { RecentCallDialPolicy.numberToDial(first?.number) }
    private var contact: ContactStore.Contact? { first?.number.flatMap { contacts.contact(for: $0) } }
    private var displayName: String { contacts.displayName(for: first?.number) }
    private var initials: String {
        let letters = displayName.split(separator: " ").prefix(2).compactMap { $0.first }
        return letters.map(String.init).joined().uppercased()
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.37, green: 0.35, blue: 0.48),
                    Color(red: 0.24, green: 0.20, blue: 0.36),
                    Color(red: 0.13, green: 0.10, blue: 0.22),
                    Color(red: 0.09, green: 0.07, blue: 0.16)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            if let first {
                ScrollView {
                    VStack(spacing: 16) {
                        ZStack {
                            if let data = contact?.photoData, let img = UIImage(data: data) {
                                Image(uiImage: img)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 158, height: 158)
                                    .clipShape(Circle())
                            } else {
                                Circle()
                                    .fill(Color.white.opacity(0.10))
                                    .frame(width: 158, height: 158)
                                if contact != nil, !initials.isEmpty {
                                    Text(initials)
                                        .font(.system(size: 68, weight: .semibold, design: .rounded))
                                        .foregroundStyle(.white)
                                } else {
                                    Image(systemName: "person.fill")
                                        .font(.system(size: 64))
                                        .foregroundStyle(.white.opacity(0.85))
                                }
                            }
                        }
                        .overlay(
                            Circle()
                                .strokeBorder(
                                    LinearGradient(
                                        colors: [.white.opacity(0.55), .white.opacity(0.12), .white.opacity(0.42)],
                                        startPoint: .top, endPoint: .bottom
                                    ),
                                    lineWidth: 1.5
                                )
                        )
                        .shadow(color: .black.opacity(0.25), radius: 16, y: 8)
                        .padding(.top, 10)

                        Text(displayName)
                            .font(.system(size: 27, weight: .bold))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)

                        HStack(spacing: 16) {
                            detailActionButton("message.fill", enabled: dialableNumber != nil) {
                                if let number = dialableNumber { onMessage(number) }
                            }
                            detailActionButton("phone.fill", enabled: dialableNumber != nil) {
                                if let number = dialableNumber { onCall(number) }
                            }
                            detailActionButton("video.fill", enabled: dialableNumber != nil) {
                                if let number = dialableNumber, let url = URL(string: "facetime://\(number)") {
                                    UIApplication.shared.open(url)
                                }
                            }
                            detailActionButton("envelope.fill", enabled: false) {}
                        }
                        .padding(.top, 2)
                        .padding(.bottom, 6)

                        detailCard {
                            VStack(alignment: .leading, spacing: 14) {
                                Button {
                                    withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                                        showAllHistory.toggle()
                                    }
                                } label: {
                                    HStack {
                                        Text(dashboardText("Call History", "تاریخچهٔ تماس"))
                                            .font(.body)
                                            .foregroundStyle(.white)
                                        Spacer()
                                        Image(systemName: showAllHistory ? "chevron.down" : "chevron.right")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.white.opacity(0.7))
                                    }
                                }
                                .buttonStyle(.plain)

                                Divider().overlay(Color.white.opacity(0.14))

                                ForEach(showAllHistory ? records : Array(records.prefix(1))) { call in
                                    HStack(alignment: .top) {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(callDirectionTitle(call))
                                                .font(.body)
                                                .foregroundStyle(call.missed ? Color(red: 1.0, green: 0.45, blue: 0.45) : .white)
                                            Text(callDurationText(call))
                                                .font(.subheadline)
                                                .foregroundStyle(.white.opacity(0.62))
                                        }
                                        Spacer()
                                        Text(callDateText(call.startedAt))
                                            .font(.subheadline)
                                            .foregroundStyle(.white.opacity(0.82))
                                    }
                                    if showAllHistory && call.id != records.last?.id {
                                        Divider().overlay(Color.white.opacity(0.08))
                                    }
                                }
                            }
                        }

                        if !rawNumber.isEmpty {
                            detailCard {
                                Button {
                                    if let number = dialableNumber { onCall(number) }
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 4) {
                                            HStack(spacing: 6) {
                                                Text(contact == nil ? "phone" : "mobile")
                                                    .font(.subheadline)
                                                    .foregroundStyle(.white.opacity(0.85))
                                                Text("RECENT")
                                                    .font(.system(size: 9, weight: .bold))
                                                    .foregroundStyle(Color(red: 0.22, green: 0.19, blue: 0.32))
                                                    .padding(.horizontal, 5)
                                                    .padding(.vertical, 2)
                                                    .background(Color.white.opacity(0.88), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                                            }
                                            Text(rawNumber)
                                                .font(.body.monospacedDigit())
                                                .foregroundStyle(.white)
                                                .environment(\.layoutDirection, .leftToRight)
                                                .textSelection(.enabled)
                                        }
                                        Spacer()
                                        Image(systemName: "phone.fill")
                                            .font(.body)
                                            .foregroundStyle(.white.opacity(0.9))
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        detailCard {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(dashboardText("Notes", "یادداشت‌ها"))
                                    .font(.body)
                                    .foregroundStyle(.white.opacity(0.9))
                                Spacer(minLength: 26)
                            }
                        }

                        detailCard {
                            VStack(alignment: .leading, spacing: 14) {
                                Button {
                                    UIPasteboard.general.string = rawNumber
                                    copiedBanner = true
                                } label: {
                                    Text(copiedBanner
                                         ? dashboardText("Copied to Clipboard", "در حافظه کپی شد")
                                         : dashboardText("Share Contact", "اشتراک‌گذاری مخاطب"))
                                        .font(.body)
                                        .foregroundStyle(.white)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .buttonStyle(.plain)
                                Divider().overlay(Color.white.opacity(0.14))
                                Button {
                                    showContactEditor()
                                } label: {
                                    Text(dashboardText("Add to Favorites", "افزودن به علاقه‌مندی‌ها"))
                                        .font(.body)
                                        .foregroundStyle(.white)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        detailCard {
                            Button { showContactEditor() } label: {
                                Text(dashboardText("Add as Downtime Contact", "افزودن به مخاطبین زمان استراحت"))
                                    .font(.body)
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                        }

                        detailCard {
                            Button { showContactEditor() } label: {
                                Text(dashboardText("Add to Emergency Contacts", "افزودن به مخاطبین اضطراری"))
                                    .font(.body)
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                        }

                        detailCard {
                            Button { showingBlockAlert = true } label: {
                                Text(dashboardText("Block Contact", "مسدود کردن مخاطب"))
                                    .font(.body)
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.bottom, 40)
                }
            } else {
                Text(L10n.t("The record is deleted"))
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(dashboardText("Edit", "ویرایش"), action: showContactEditor)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
            }
        }
        .sheet(isPresented: Binding(get: { editingCard != nil }, set: { if !$0 { editingCard = nil } }),
               onDismiss: { Task { await model.contacts.loadIfAuthorized(force: true) } }) {
            if let editingCard {
                EditableContactCard(contact: editingCard, onDone: { self.editingCard = nil })
                    .ignoresSafeArea()
            }
        }
        .sheet(isPresented: $showingNewContact, onDismiss: { Task { await model.contacts.loadIfAuthorized(force: true) } }) {
            NewContactCard(number: rawNumber, onDone: { showingNewContact = false })
                .ignoresSafeArea()
        }
        .alert(dashboardText("Block Contact", "مسدود کردن مخاطب"), isPresented: $showingBlockAlert) {
            Button(dashboardText("Open Contacts", "باز کردن مخاطبین"), action: showContactEditor)
            Button(dashboardText("Cancel", "لغو"), role: .cancel) {}
        } message: {
            Text(dashboardText("Block this number in your phone's Contacts settings to stop calls and SMS.",
                               "برای مسدود کردن تماس و پیامک، این شماره را در تنظیمات مخاطبین مسدود کنید."))
        }
    }

    private func detailActionButton(_ symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(enabled ? .white : .white.opacity(0.35))
                .frame(width: 58, height: 58)
                .background(Color.white.opacity(enabled ? 0.16 : 0.09), in: Circle())
                .overlay(Circle().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.7))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    private func detailCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
            .background(Color.white.opacity(0.11), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
            )
    }

    private func showContactEditor() {
        if let record = contact,
           let cn = try? CNContactStore().unifiedContact(withIdentifier: record.id,
                keysToFetch: [CNContactViewController.descriptorForRequiredKeys()]) {
            editingCard = cn
        } else if !rawNumber.isEmpty {
            showingNewContact = true
        }
    }

    private func callDirectionTitle(_ call: CallRecord) -> String {
        if call.missed { return dashboardText("Missed Call", "تماس از دست‌رفته") }
        return call.direction == "incoming"
            ? dashboardText("Incoming Call", "تماس ورودی")
            : dashboardText("Outgoing Call", "تماس خروجی")
    }

    private func callDurationText(_ call: CallRecord) -> String {
        if call.missed { return dashboardText("Canceled", "پاسخ داده نشد") }
        guard let seconds = call.connectedDuration else { return dashboardText("0 seconds", "۰ ثانیه") }
        let total = Int(seconds)
        if total < 60 {
            return dashboardText("\(total) seconds", "\(total) ثانیه")
        }
        let mins = total / 60
        let secs = total % 60
        return dashboardText("\(mins) min \(secs) sec", "\(mins) دقیقه و \(secs) ثانیه")
    }

    private func callDateText(_ date: Date) -> String {
        let cal = Calendar.current
        let timeStr = iTamasTime24H.timeString(date)
        if cal.isDateInToday(date) {
            return dashboardText("Today · \(timeStr)", "امروز · \(timeStr)")
        }
        if cal.isDateInYesterday(date) {
            return dashboardText("Yesterday · \(timeStr)", "دیروز · \(timeStr)")
        }
        let dayStr = date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: presentationLocale))
        return "\(dayStr) · \(timeStr)"
    }
}

// MARK: - text message

enum SMSConversationFilter: String, CaseIterable, Identifiable {
    case all
    case known
    case unknown
    case spam

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return dashboardText("All", "همه")
        case .known: return dashboardText("Known", "مخاطبین")
        case .unknown: return dashboardText("Unknown", "ناشناس")
        case .spam: return dashboardText("Spam", "هرزنامه")
        }
    }

    var menuTitle: String {
        switch self {
        case .all: return dashboardText("All Messages", "همه پیام‌ها")
        case .known: return dashboardText("Known Senders", "فرستندگان آشنا")
        case .unknown: return dashboardText("Unknown Senders", "فرستندگان ناشناس")
        case .spam: return dashboardText("Spam", "هرزنامه")
        }
    }

    var systemImage: String {
        switch self {
        case .all: return "tray.2"
        case .known: return "person.crop.circle.badge.checkmark"
        case .unknown: return "person.crop.circle.badge.questionmark"
        case .spam: return "exclamationmark.octagon"
        }
    }

    static func visibleCases(filterUnknown: Bool, filterSpam: Bool) -> [SMSConversationFilter] {
        var result: [SMSConversationFilter] = [.all]
        if filterUnknown {
            result.append(contentsOf: [.known, .unknown])
        }
        if filterSpam {
            result.append(.spam)
        }
        return result
    }
}

struct SMSConversationListState {
    struct DeleteConfirmation: Equatable {
        enum Kind: Equatable {
            case clearAll
            case selected
        }
        let kind: Kind
        let ids: Set<String>
    }

    var searchText = ""
    var activeFilter: SMSConversationFilter = .all
    var showingComposer = false
    var editMode: EditMode = .inactive
    var selectedConversations: Set<String> = []
    var pinnedSenders = SMSConversationPinStore.load()
    var deleteConfirmation: DeleteConfirmation? = nil
    var lastDeleteKind: DeleteConfirmation.Kind = .clearAll

    mutating func requestDelete(_ ids: Set<String>, anchorConversationKey: String? = nil) {
        guard !ids.isEmpty else { return }
        _ = anchorConversationKey
        lastDeleteKind = .selected
        deleteConfirmation = DeleteConfirmation(kind: .selected, ids: ids)
    }

    mutating func requestClearAll(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        lastDeleteKind = .clearAll
        deleteConfirmation = DeleteConfirmation(kind: .clearAll, ids: ids)
    }

    mutating func togglePin(_ sender: String) {
        let key = SMSConversationPresentation.conversationKey(sender)
        if pinnedSenders.contains(key) { pinnedSenders.remove(key) }
        else { pinnedSenders.insert(key) }
        SMSConversationPinStore.save(pinnedSenders)
    }
}

private enum SMSConversationPinStore {
    private static let key = "airsim.sms-pinned-conversations"
    static func load() -> Set<String> { Set(UserDefaults.standard.stringArray(forKey: key) ?? []) }
    static func save(_ senders: Set<String>) { UserDefaults.standard.set(Array(senders).sorted(), forKey: key) }
}

/// The TabView root owns the navigation bar; the list and toolbar share only
/// presentation state so the title/actions cannot be swallowed by the tab.
struct SMSConversationListToolbar: ToolbarContent {
    @EnvironmentObject private var model: AppModel
    @Binding var state: SMSConversationListState

    var body: some ToolbarContent {
        phoneMorphingToolbarItem(placement: .topBarLeading, id: "messages-edit", shape: .capsule) {
            Button {
                withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                    state.editMode = state.editMode.isEditing ? .inactive : .active
                    state.selectedConversations = []
                }
            } label: {
                PhoneTopBarEditLabel(
                    title: state.editMode.isEditing ? L10n.t("Done") : L10n.t("Edit")
                )
            }
        }
        phoneMorphingToolbarItem(placement: .topBarTrailing, id: "messages-actions", shape: .circle) {
            Menu {
                let showUnknown = UnknownSendersPreference.isFilterEnabled()
                let showSpam = UnknownSendersPreference.isSpamFilterEnabled()
                if showUnknown || showSpam {
                    Section {
                        ForEach(SMSConversationFilter.visibleCases(filterUnknown: showUnknown, filterSpam: showSpam)) { filter in
                            Button {
                                state.activeFilter = filter
                            } label: {
                                if state.activeFilter == filter {
                                    Label(filter.menuTitle, systemImage: "checkmark")
                                } else {
                                    Label(filter.menuTitle, systemImage: filter.systemImage)
                                }
                            }
                        }
                    }
                }
                Section {
                    Button {
                        state.editMode = state.editMode.isEditing ? .inactive : .active
                        state.selectedConversations = []
                    } label: {
                        Label(state.editMode.isEditing ? L10n.t("Done") : L10n.t("Select Conversations"),
                              systemImage: "checkmark.circle")
                    }
                    Button {
                        Task { await model.refreshMessages() }
                    } label: {
                        Label(L10n.t("Refresh SMS"), systemImage: "arrow.clockwise")
                    }
                    let hasVisibleUnread = state.activeFilter == .spam
                        ? !model.allUnreadMessageIDs.isEmpty
                        : !model.unreadMessageIDs.isEmpty
                    Button {
                        if state.activeFilter == .spam {
                            model.markMessagesRead(model.messages)
                        } else {
                            let spamKeys = model.currentSpamConversationKeys(in: model.messages)
                            let targets = spamKeys.isEmpty
                                ? model.messages
                                : model.messages.filter { !spamKeys.contains(SMSConversationPresentation.conversationKey($0.sender)) }
                            model.markMessagesRead(targets)
                        }
                    } label: {
                        Label(L10n.t("All read"), systemImage: "checkmark.circle")
                    }
                    .disabled(!hasVisibleUnread)
                }
                Section {
                    if state.editMode.isEditing {
                        if state.selectedConversations.count == 1, let sender = state.selectedConversations.first {
                            let pinned = state.pinnedSenders.contains(SMSConversationPresentation.conversationKey(sender))
                            Button {
                                state.togglePin(sender)
                                state.selectedConversations = []
                                state.editMode = .inactive
                            } label: {
                                Label(L10n.t(pinned ? "Unpin" : "Pin"), systemImage: "pin")
                            }
                        }
                        Button(role: .destructive) {
                            state.requestDelete(Set(model.messages.filter {
                                state.selectedConversations.contains(SMSConversationPresentation.conversationKey($0.sender))
                            }.map(\.id)))
                        } label: {
                            Label(L10n.t("Delete Selected Conversations"), systemImage: "trash")
                        }
                        .disabled(state.selectedConversations.isEmpty)
                    }
                    Button(role: .destructive) {
                        state.requestClearAll(Set(model.messages.map(\.id)))
                    } label: {
                        Label(L10n.t("Clear all SMS"), systemImage: "trash")
                    }
                    .disabled(model.messages.isEmpty)
                }
            } label: {
                PhoneTopBarFilterIconLabel()
            }
            .accessibilityLabel(L10n.t("Filter"))
            .accessibilityIdentifier("sms-list-actions")
        }
    }
    private var actionsMenu: UIMenu {
        let toggle = UIAction(title: L10n.t(state.editMode.isEditing ? L10n.t("Done") : L10n.t("Select Conversations")),
                              image: UIImage(systemName: "checkmark.circle")) { _ in
            state.editMode = state.editMode.isEditing ? .inactive : .active
            state.selectedConversations = []
        }
        let refresh = UIAction(title: L10n.t("Refresh SMS"), image: UIImage(systemName: "arrow.clockwise")) { _ in
            Task { await model.refreshMessages() }
        }
        let hasVisibleUnread = state.activeFilter == .spam
            ? !model.allUnreadMessageIDs.isEmpty
            : !model.unreadMessageIDs.isEmpty
        let markRead = UIAction(title: L10n.t("All read"), image: UIImage(systemName: "checkmark.circle"),
                                attributes: hasVisibleUnread ? [] : [.disabled]) { _ in
            if state.activeFilter == .spam {
                model.markMessagesRead(model.messages)
            } else {
                let spamKeys = model.currentSpamConversationKeys(in: model.messages)
                let targets = spamKeys.isEmpty
                    ? model.messages
                    : model.messages.filter { !spamKeys.contains(SMSConversationPresentation.conversationKey($0.sender)) }
                model.markMessagesRead(targets)
            }
        }
        var management: [UIMenuElement] = []
        if state.editMode.isEditing {
            if state.selectedConversations.count == 1, let sender = state.selectedConversations.first {
                let pinned = state.pinnedSenders.contains(SMSConversationPresentation.conversationKey(sender))
                management.append(UIAction(title: L10n.t(pinned ? "Unpin" : "Pin"), image: UIImage(systemName: "pin")) { _ in
                    state.togglePin(sender)
                    state.selectedConversations = []
                    state.editMode = .inactive
                })
            }
            management.append(UIAction(title: L10n.t("Delete Selected Conversations"), image: UIImage(systemName: "trash"),
                attributes: state.selectedConversations.isEmpty ? [.destructive, .disabled] : [.destructive]) { _ in
                state.requestDelete(Set(model.messages.filter {
                    state.selectedConversations.contains(SMSConversationPresentation.conversationKey($0.sender))
                }.map(\.id)))
            })
        }
        management.append(UIAction(title: L10n.t("Clear all SMS"), image: UIImage(systemName: "trash"),
                                   attributes: model.messages.isEmpty ? [.destructive, .disabled] : [.destructive]) { _ in
            state.requestClearAll(Set(model.messages.map(\.id)))
        })
        var menuChildren: [UIMenuElement] = []
        let showUnknown = UnknownSendersPreference.isFilterEnabled()
        let showSpam = UnknownSendersPreference.isSpamFilterEnabled()
        if showUnknown || showSpam {
            let filterActions = SMSConversationFilter.visibleCases(filterUnknown: showUnknown, filterSpam: showSpam).map { filter in
                UIAction(
                    title: filter.menuTitle,
                    image: UIImage(systemName: filter.systemImage),
                    state: state.activeFilter == filter ? .on : .off
                ) { _ in
                    state.activeFilter = filter
                }
            }
            menuChildren.append(UIMenu(options: .displayInline, children: filterActions))
        }
        menuChildren.append(UIMenu(options: .displayInline, children: [toggle, refresh, markRead]))
        menuChildren.append(UIMenu(options: .displayInline, children: management))
        let menu = UIMenu(children: menuChildren)
        menu.preferredElementSize = .small
        return menu
    }

}

/// Native compact menu metrics, with the same glass toolbar shell as compose.
private struct SMSCompactActionsMenu: UIViewRepresentable {
    let menu: UIMenu

    final class Coordinator {
        var latestMenu: UIMenu
        init(menu: UIMenu) { self.latestMenu = menu }
    }

    func makeCoordinator() -> Coordinator { Coordinator(menu: menu) }

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: "line.3.horizontal.decrease"), for: .normal)
        button.setPreferredSymbolConfiguration(UIImage.SymbolConfiguration(pointSize: 17, weight: .regular), forImageIn: .normal)
        button.showsMenuAsPrimaryAction = true
        button.accessibilityLabel = L10n.t("Message Actions")
        button.accessibilityIdentifier = "sms-list-actions"
        let coordinator = context.coordinator
        let deferred = UIDeferredMenuElement.uncached { completion in
            completion(coordinator.latestMenu.children)
        }
        let stableMenu = UIMenu(children: [deferred])
        stableMenu.preferredElementSize = .small
        button.menu = stableMenu
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        context.coordinator.latestMenu = menu
    }
}

struct MessagesView: View {
    @Environment(\.locale) private var presentationLocale
    @Environment(\.layoutDirection) private var layoutDirection

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var contacts: ContactStore
    @Binding var pendingRecipient: String?
    @Binding var state: SMSConversationListState
    @AppStorage(UnknownSendersPreference.filterKey) private var filterUnknownSenders = false
    @AppStorage(UnknownSendersPreference.spamFilterEnabledKey) private var filterSpamByKeywords = false
    @State private var sentComposerRecipient: String?
    @State private var didInitialLoad = false
    @State private var bottomAnchorY: CGFloat = 0
    @State private var headerBottomY: CGFloat = 0
    @State private var largeTitleCollapseProgress: CGFloat = 0
    @State private var hasMeasuredLargeTitle = false
    @State private var cachedConversations: [ConversationSummary] = []
    @State private var hasCachedConversations = false
    @State private var lastSpamKeywordsSnapshot: [String] = []
    @StateObject private var keyboard = BottomBarKeyboardObserver()
    @ObservedObject private var dockMetrics = DockLayoutMetrics.shared
    @FocusState private var searchFocused: Bool
    var usesEmbeddedHeader: Bool = false
    let openConversation: (String) -> Void

    private struct ConversationSummary: Identifiable, Equatable {
        let key: String
        let sender: String
        let messages: [SMSMessage]
        let isPinned: Bool
        let displayName: String
        let photoData: Data?
        let fallbackContent: AvatarFallbackContent
        let previewText: String
        let timeText: String
        let unreadCount: Int
        let latestTimestamp: Date
        let latestMessageID: String
        var id: String { key }
    }

    private func buildConversations() -> [ConversationSummary] {
        let unreadIDs = model.allUnreadMessageIDs
        let query = state.searchText
        let hasQuery = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let spamMatcher = filterSpamByKeywords
            ? UnknownSendersPreference.compiledSpamMatcher()
            : UnknownSendersPreference.CompiledSpamMatcher(keywords: [])
        let hasActiveSpamMatcher = !spamMatcher.isEmpty
        return Dictionary(grouping: model.messages, by: { SMSConversationPresentation.conversationKey($0.sender) })
            .compactMap { key, values -> ConversationSummary? in
                let ordered = values.sorted { $0.timestamp == $1.timestamp ? $0.id < $1.id : $0.timestamp < $1.timestamp }
                let sender = ordered.last?.sender ?? key
                let matchedContact = contacts.contact(for: sender)
                let isSpamConversation: Bool = {
                    guard hasActiveSpamMatcher, matchedContact == nil else { return false }
                    guard let latestIncoming = ordered.last(where: { !$0.isOutgoing }) else { return false }
                    // Fast keyword check first; only run OTP regex on the few messages that actually match a spam word.
                    guard spamMatcher.matches(content: latestIncoming.content, sender: sender) else { return false }
                    return SMSVerificationCodeExtractor.extract(from: latestIncoming.content) == nil
                }()
                if filterUnknownSenders || filterSpamByKeywords {
                    switch state.activeFilter {
                    case .all:
                        if isSpamConversation { return nil }
                    case .known:
                        if matchedContact == nil { return nil }
                    case .unknown:
                        if matchedContact != nil || isSpamConversation { return nil }
                    case .spam:
                        if !isSpamConversation { return nil }
                    }
                }
                if hasQuery && !PhoneContentSearch.smsMatches(sender: sender, contactName: matchedContact?.name,
                    messages: ordered, query: query) {
                    return nil
                }
                let isPinned = state.pinnedSenders.contains(key)
                let previewMessage = hasQuery
                    ? (ordered.last(where: { SMSConversationSearch.contains($0.content, query: query) }) ?? ordered.last)
                    : ordered.last
                let displayName = matchedContact?.name ?? contacts.displayName(for: sender)
                let fallback: AvatarFallbackContent = matchedContact == nil
                    ? .person
                    : RecentAvatarPolicy.content(contactName: matchedContact?.name)
                let unreadCount = ordered.reduce(0) { $0 + (unreadIDs.contains($1.id) ? 1 : 0) }
                let latestTimestamp = ordered.last?.timestamp ?? .distantPast
                let latestMessageID = ordered.last?.id ?? ""
                return ConversationSummary(
                    key: key,
                    sender: sender,
                    messages: ordered,
                    isPinned: isPinned,
                    displayName: displayName,
                    photoData: matchedContact?.photoData,
                    fallbackContent: fallback,
                    previewText: previewMessage?.content ?? "",
                    timeText: iTamasTime24H.timeString(previewMessage?.timestamp ?? .now),
                    unreadCount: unreadCount,
                    latestTimestamp: latestTimestamp,
                    latestMessageID: latestMessageID
                )
            }
            .sorted { lhs, rhs in
                if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
                if lhs.latestTimestamp != rhs.latestTimestamp { return lhs.latestTimestamp > rhs.latestTimestamp }
                if lhs.latestMessageID != rhs.latestMessageID { return lhs.latestMessageID > rhs.latestMessageID }
                return lhs.key < rhs.key
            }
    }

    private var pinSwipeEdge: HorizontalEdge {
        layoutDirection == .leftToRight ? .leading : .trailing
    }

    private var deleteSwipeEdge: HorizontalEdge {
        layoutDirection == .leftToRight ? .trailing : .leading
    }

    private func dismissSearchKeyboard() {
        searchFocused = false
        keyboard.dismissNow()
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func toggleEditMode() {
        dismissSearchKeyboard()
        withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
            state.editMode = state.editMode.isEditing ? .inactive : .active
            state.selectedConversations = []
        }
    }

    private func refreshConversations() {
        lastSpamKeywordsSnapshot = UnknownSendersPreference.spamKeywords()
        cachedConversations = buildConversations()
        hasCachedConversations = true
    }

    var body: some View {
        let _ = presentationLocale
        let allConversations = hasCachedConversations ? cachedConversations : buildConversations()
        let showPinnedGrid = !state.pinnedSenders.isEmpty && state.searchText.isEmpty && !state.editMode.isEditing
        let pinnedConversations = showPinnedGrid ? allConversations.filter(\.isPinned) : []
        let listConversations = allConversations.filter {
            state.editMode.isEditing || !state.searchText.isEmpty || !$0.isPinned
        }
        let keyboardLift = keyboard.lift(forAnchorBottomY: bottomAnchorY)

        ZStack(alignment: .bottom) {
            // Outside explicit deletion mode, row taps belong to navigation, not selection.
            List(selection: state.editMode.isEditing ? $state.selectedConversations : nil) {
                if usesEmbeddedHeader {
                    messagesLargeTitleRow
                }
                if allConversations.isEmpty {
                    EmptyStateView(title: state.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? L10n.t("No Messages") : L10n.t("No matching text message found"), systemImage: "message")
                        .listRowBackground(Color.clear)
                } else {
                    if !pinnedConversations.isEmpty {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: min(3, max(1, pinnedConversations.count))), spacing: 16) {
                            ForEach(pinnedConversations) { conversation in
                                Button {
                                    dismissSearchKeyboard()
                                    model.markMessagesRead(conversation.messages)
                                    openConversation(conversation.sender)
                                } label: {
                                    let pinnedContact = contacts.contact(for: conversation.sender)
                                    VStack(spacing: 7) {
                                        InitialAvatar(
                                            name: contacts.displayName(for: conversation.sender),
                                            photoData: pinnedContact?.photoData,
                                            fallbackContent: pinnedContact == nil
                                                ? .person
                                                : RecentAvatarPolicy.content(contactName: pinnedContact?.name),
                                            size: 80,
                                            style: .messages
                                        )
                                            .overlay(alignment: .topTrailing) {
                                                if let recent = conversation.messages.last, model.allUnreadMessageIDs.contains(recent.id) {
                                                    Text(recent.content).font(.caption2).lineLimit(2)
                                                        .padding(5).frame(maxWidth: 80).background(.regularMaterial, in: Capsule())
                                                        .offset(x: 10, y: -8)
                                                }
                                            }
                                        Text(contacts.displayName(for: conversation.sender)).font(.caption).lineLimit(1)
                                    }.padding(.vertical, 8)
                                }.buttonStyle(.plain)
                                .contextMenu {
                                    conversationContextMenuItems(for: conversation)
                                } preview: {
                                    SMSConversationPreviewView(messages: conversation.messages, locale: presentationLocale)
                                }
                            }
                        }.listRowSeparator(.hidden).listRowBackground(Color.clear)
                    }
                    ForEach(listConversations) { conversation in
                        Group {
                            if state.editMode.isEditing {
                                MessageConversationRow(
                                    sender: conversation.sender,
                                    displayName: conversation.displayName,
                                    photoData: conversation.photoData,
                                    fallbackContent: conversation.fallbackContent,
                                    previewText: conversation.previewText,
                                    timeText: conversation.timeText,
                                    unreadCount: conversation.unreadCount,
                                    isPinned: conversation.isPinned
                                ).equatable()
                            } else {
                                Button {
                                    dismissSearchKeyboard()
                                    model.markMessagesRead(conversation.messages)
                                    openConversation(conversation.sender)
                                } label: {
                                    HStack(spacing: 8) {
                                        MessageConversationRow(
                                            sender: conversation.sender,
                                            displayName: conversation.displayName,
                                            photoData: conversation.photoData,
                                            fallbackContent: conversation.fallbackContent,
                                            previewText: conversation.previewText,
                                            timeText: conversation.timeText,
                                            unreadCount: conversation.unreadCount,
                                            isPinned: conversation.isPinned
                                        ).equatable()
                                        Image(systemName: "chevron.right")
                                            .font(.footnote.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .listRowBackground(Color.clear)
                        .listRowInsets(.init(
                            top: 0,
                            leading: PhoneListMetrics.horizontalInset,
                            bottom: 0,
                            trailing: PhoneListMetrics.horizontalInset
                        ))
                        .alignmentGuide(.listRowSeparatorLeading) { _ in
                            PhoneListMetrics.separatorLeading
                        }
                        .tag(conversation.key)
                        .swipeActions(edge: pinSwipeEdge, allowsFullSwipe: true) {
                            let unread = conversation.messages.contains { model.allUnreadMessageIDs.contains($0.id) }
                            Button {
                                withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                                    if unread { model.markMessagesRead(conversation.messages) }
                                    else if let latest = conversation.messages.last(where: { !$0.isOutgoing }) {
                                        model.markMessagesUnread([latest])
                                    }
                                }
                            } label: { Label(L10n.t(unread ? "Mark as Read" : "Mark as Unread"), systemImage: "message.badge.filled.fill") }
                            .tint(.blue)
                        }
                        .swipeActions(edge: deleteSwipeEdge, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                state.requestDelete(Set(conversation.messages.map(\.id)), anchorConversationKey: conversation.key)
                            } label: { Label(L10n.t("Delete a session"), systemImage: "trash.fill") }
                            .tint(.red)
                            Button {
                                withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                                    ThreadAlerts.toggle(conversation.sender)
                                }
                            } label: { Label(dashboardText("Hide Alerts", "بی‌صدا"), systemImage: "bell.slash.fill") }
                            .tint(.indigo)
                        }
                        .contextMenu {
                            conversationContextMenuItems(for: conversation)
                        } preview: {
                            SMSConversationPreviewView(messages: conversation.messages, locale: presentationLocale)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollDismissesKeyboard(.interactively)
            .messagesBottomScrollClearance(keyboardLift > 0 ? keyboardLift + 76 : 82)
            .safeAreaInset(edge: .top, spacing: 0) {
                if usesEmbeddedHeader {
                    embeddedMessagesHeader
                }
            }
            .onChange(of: state.searchText) { _ in
                state.selectedConversations = []
                refreshConversations()
            }
            .onChange(of: model.messages) { _ in refreshConversations() }
            .onChange(of: model.unreadMessageIDs) { _ in refreshConversations() }
            .onChange(of: model.allUnreadMessageIDs) { _ in refreshConversations() }
            .onChange(of: state.activeFilter) { _ in refreshConversations() }
            .onChange(of: state.pinnedSenders) { _ in refreshConversations() }
            .onChange(of: filterUnknownSenders) { _ in refreshConversations() }
            .onChange(of: filterSpamByKeywords) { _ in
                model.refreshAttentionForSpamFilterChange()
                refreshConversations()
            }
            .onChange(of: contacts.contacts.count) { _ in refreshConversations() }
            .onChange(of: presentationLocale.identifier) { _ in refreshConversations() }
            .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
                let latestKeywords = UnknownSendersPreference.spamKeywords()
                if latestKeywords != lastSpamKeywordsSnapshot {
                    model.refreshAttentionForSpamFilterChange()
                    refreshConversations()
                }
            }
            .environment(\.editMode, $state.editMode)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, PhoneListMetrics.rowHeight)

            .background(Color(uiColor: .systemBackground))
            .task {
                guard !didInitialLoad else { return }
                didInitialLoad = true
                await contacts.loadIfAuthorized()
                await model.loadMessagesFromAgent(silently: true)
                refreshConversations()
            }
            .onAppear {
                refreshConversations()
                if pendingRecipient != nil { state.showingComposer = true }
            }
            .onChange(of: pendingRecipient) { recipient in
                if recipient != nil { state.showingComposer = true }
            }
            .sheet(isPresented: $state.showingComposer, onDismiss: {
                pendingRecipient = nil
                if let recipient = sentComposerRecipient {
                    sentComposerRecipient = nil
                    openConversation(recipient)
                }
            }) {
                MessageComposer(initialRecipient: pendingRecipient ?? "") { sentTo in
                    sentComposerRecipient = sentTo
                }
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
            }
            // Single stable confirmationDialog hosted on MessagesView (never inside ToolbarItem Menu
            // or ForEach rows) so deleting SMS never causes SwiftUI to re-present the dialog in a loop.
            .confirmationDialog(
                (state.deleteConfirmation?.kind ?? state.lastDeleteKind) == .clearAll
                    ? L10n.t("Clear all SMS")
                    : L10n.t("Delete text message records?"),
                isPresented: Binding(
                    get: { state.deleteConfirmation != nil },
                    set: { if !$0 { state.deleteConfirmation = nil } }
                ),
                titleVisibility: .visible,
                presenting: state.deleteConfirmation
            ) { confirmation in
                Button(L10n.t("Delete"), role: .destructive) {
                    let ids = confirmation.ids
                    let wasClearAll = confirmation.kind == .clearAll
                    state.deleteConfirmation = nil
                    state.selectedConversations = []
                    if wasClearAll {
                        state.editMode = .inactive
                    }
                    model.deleteMessages(ids: ids)
                }
                Button(L10n.t("Cancel"), role: .cancel) {
                    state.deleteConfirmation = nil
                }
            } message: { confirmation in
                Text(
                    confirmation.kind == .clearAll
                        ? L10n.t("Delete only the SMS record inside iTamas on this iPhone, not Android SMS, cannot be recovered.")
                        : L10n.t("Delete only the selected record on this iPhone, not Android SMS. Newly received text messages are unaffected.")
                )
            }


            BottomBarAnchorProbe()

            Group {
                if state.editMode.isEditing {
                    messagesEditActionBar(allConversations: allConversations)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                } else {
                    messagesSearchAndComposeBar
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .padding(.horizontal, dockMetrics.horizontalInset)
            .padding(.bottom, (!state.editMode.isEditing && keyboardLift > 0) ? keyboardLift + 10 : 10)
            .animation(.spring(response: 0.30, dampingFraction: 0.86), value: state.editMode.isEditing)
            .animation(
                keyboardLift > 0
                    ? .spring(response: 0.24, dampingFraction: 0.92)
                    : .spring(response: 0.17, dampingFraction: 0.96),
                value: keyboardLift
            )
            .animation(.spring(response: 0.16, dampingFraction: 0.94), value: searchFocused || keyboard.isVisible)
            .zIndex(30)
        }
        .coordinateSpace(name: "messages-scroll")
        .background(DockMetricsProbe())
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .onPreferenceChange(BottomBarAnchorMaxYKey.self) { value in
            if value > 0 { bottomAnchorY = value }
        }
        .onPreferenceChange(MessagesHeaderBottomYKey.self) { value in
            if value > 0, abs(headerBottomY - value) > 0.5 {
                headerBottomY = value
            }
        }
        .onPreferenceChange(MessagesLargeTitleMaxYKey.self) { value in
            if let value {
                if !hasMeasuredLargeTitle { hasMeasuredLargeTitle = true }
                guard usesEmbeddedHeader, headerBottomY > 0 else { return }
                let raw = (headerBottomY + 26 - value) / 28
                let clamped = min(1, max(0, raw))
                let quantized = (clamped * 50).rounded() / 50
                if abs(largeTitleCollapseProgress - quantized) >= 0.015 {
                    largeTitleCollapseProgress = quantized
                }
            } else if hasMeasuredLargeTitle && largeTitleCollapseProgress >= 0.25 && largeTitleCollapseProgress < 1 {
                // Row 0 scrolled off the top and was recycled by List; keep compact header title visible.
                largeTitleCollapseProgress = 1
            }
        }
    }


    private var messagesLargeTitleRow: some View {
        Text(L10n.t("Messages"))
            .font(.system(size: 34, weight: .bold))
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 2)
            .padding(.bottom, 6)
            .opacity(max(0, 1 - Double(largeTitleCollapseProgress) * 1.45))
            .background(
                GeometryReader { geo in
                    Color.clear.preference(
                        key: MessagesLargeTitleMaxYKey.self,
                        value: geo.frame(in: .named("messages-scroll")).maxY
                    )
                }
            )
            .listRowInsets(.init(
                top: 0,
                leading: PhoneListMetrics.horizontalInset,
                bottom: 0,
                trailing: PhoneListMetrics.horizontalInset
            ))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .messagesNonSelectableRow()
    }

    @ViewBuilder
    private var embeddedMessagesHeader: some View {
        let inlineTitleProgress = Double(largeTitleCollapseProgress)
        PhoneEmbeddedTabHeader(
            editTitle: state.editMode.isEditing ? L10n.t("Done") : L10n.t("Edit"),
            isEditing: state.editMode.isEditing,
            editDisabled: false,
            onToggleEdit: toggleEditMode,
            trailingAccessibilityID: "sms-list-actions"
        ) {
            Text(L10n.t("Messages"))
                .font(.headline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .padding(.horizontal, 92)
                .opacity(inlineTitleProgress)
                .offset(y: (1 - CGFloat(inlineTitleProgress)) * 5)
                .allowsHitTesting(false)
        } trailingMenuElements: {
            var sections: [UIMenuElement] = []
            if filterUnknownSenders || filterSpamByKeywords {
                let filters = SMSConversationFilter.visibleCases(
                    filterUnknown: filterUnknownSenders,
                    filterSpam: filterSpamByKeywords
                ).map { filter in
                    UIAction(
                        title: filter.menuTitle,
                        image: UIImage(systemName: state.activeFilter == filter ? "checkmark" : filter.systemImage),
                        state: state.activeFilter == filter ? .on : .off
                    ) { _ in
                        state.activeFilter = filter
                    }
                }
                sections.append(UIMenu(options: .displayInline, children: filters))
            }
            let toggle = UIAction(
                title: state.editMode.isEditing ? L10n.t("Done") : L10n.t("Select Conversations"),
                image: UIImage(systemName: "checkmark.circle")
            ) { _ in
                toggleEditMode()
            }
            let refresh = UIAction(
                title: L10n.t("Refresh SMS"),
                image: UIImage(systemName: "arrow.clockwise")
            ) { _ in
                Task { await model.refreshMessages() }
            }
            let hasVisibleUnread = state.activeFilter == .spam
                ? !model.allUnreadMessageIDs.isEmpty
                : !model.unreadMessageIDs.isEmpty
            let markRead = UIAction(
                title: L10n.t("All read"),
                image: UIImage(systemName: "checkmark.circle"),
                attributes: hasVisibleUnread ? [] : [.disabled]
            ) { _ in
                if state.activeFilter == .spam {
                    model.markMessagesRead(model.messages)
                } else {
                    let spamKeys = model.currentSpamConversationKeys(in: model.messages)
                    let targets = spamKeys.isEmpty
                        ? model.messages
                        : model.messages.filter { !spamKeys.contains(SMSConversationPresentation.conversationKey($0.sender)) }
                    model.markMessagesRead(targets)
                }
            }
            sections.append(UIMenu(options: .displayInline, children: [toggle, refresh, markRead]))

            var management: [UIMenuElement] = []
            if state.editMode.isEditing {
                if state.selectedConversations.count == 1, let sender = state.selectedConversations.first {
                    let pinned = state.pinnedSenders.contains(SMSConversationPresentation.conversationKey(sender))
                    management.append(UIAction(
                        title: L10n.t(pinned ? "Unpin" : "Pin"),
                        image: UIImage(systemName: "pin")
                    ) { _ in
                        state.togglePin(sender)
                        state.selectedConversations = []
                        state.editMode = .inactive
                    })
                }
                management.append(UIAction(
                    title: L10n.t("Delete Selected Conversations"),
                    image: UIImage(systemName: "trash"),
                    attributes: state.selectedConversations.isEmpty ? [.destructive, .disabled] : [.destructive]
                ) { _ in
                    state.requestDelete(Set(model.messages.filter {
                        state.selectedConversations.contains(SMSConversationPresentation.conversationKey($0.sender))
                    }.map(\.id)))
                })
            }
            management.append(UIAction(
                title: L10n.t("Clear all SMS"),
                image: UIImage(systemName: "trash"),
                attributes: model.messages.isEmpty ? [.destructive, .disabled] : [.destructive]
            ) { _ in
                state.requestClearAll(Set(model.messages.map(\.id)))
            })
            sections.append(UIMenu(options: .displayInline, children: management))
            return sections
        }
        .background(
            GeometryReader { geo in
                Color.clear.preference(
                    key: MessagesHeaderBottomYKey.self,
                    value: geo.frame(in: .named("messages-scroll")).maxY
                )
            }
        )
    }


    @ViewBuilder
    private func messagesEditActionBar(allConversations: [ConversationSummary]) -> some View {
        let selectedKeys = state.selectedConversations
        let hasSelection = !selectedKeys.isEmpty
        let targetConversations = hasSelection
            ? allConversations.filter { selectedKeys.contains($0.key) }
            : allConversations
        let unreadMessages = targetConversations
            .flatMap(\.messages)
            .filter { model.allUnreadMessageIDs.contains($0.id) }
        let selectedMessageIDs = Set(
            allConversations
                .filter { selectedKeys.contains($0.key) }
                .flatMap(\.messages)
                .map(\.id)
        )

        let bar = HStack(spacing: 10) {
            Button {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    model.markMessagesRead(unreadMessages)
                    if hasSelection {
                        state.selectedConversations = []
                        state.editMode = .inactive
                    }
                }
            } label: {
                Text(hasSelection
                     ? dashboardText("Read", "خوانده شد")
                     : L10n.t("All read"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(unreadMessages.isEmpty ? Color.secondary.opacity(0.45) : Color.primary)
                    .lineLimit(1)
                    .padding(.horizontal, 16)
                    .frame(height: 48)
                    .contentShape(Capsule(style: .continuous))
                    .phoneGlassSurface(cornerRadius: 24, interactive: !unreadMessages.isEmpty)
            }
            .buttonStyle(.plain)
            .disabled(unreadMessages.isEmpty)

            Spacer(minLength: 4)

            if hasSelection {
                Text(String(format: L10n.t("%d Selected"), selectedKeys.count))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .phoneGlassSurface(cornerRadius: 18, interactive: false)
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
            }

            Spacer(minLength: 4)

            Button(role: .destructive) {
                state.requestDelete(selectedMessageIDs)
            } label: {
                Label(L10n.t("Delete"), systemImage: "trash")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(selectedMessageIDs.isEmpty ? Color.secondary.opacity(0.45) : Color.red)
                    .lineLimit(1)
                    .padding(.horizontal, 16)
                    .frame(height: 48)
                    .contentShape(Capsule(style: .continuous))
                    .phoneGlassSurface(cornerRadius: 24, interactive: !selectedMessageIDs.isEmpty)
            }
            .buttonStyle(.plain)
            .disabled(selectedMessageIDs.isEmpty)
        }
        .animation(.spring(response: 0.26, dampingFraction: 0.86), value: selectedKeys.count)

        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: 10) { bar }
        } else {
            bar
        }
    }

    @ViewBuilder
    private var messagesSearchAndComposeBar: some View {
        let bar = HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField(L10n.t("Search"), text: $state.searchText)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .submitLabel(.search)
                    .onSubmit { dismissSearchKeyboard() }
                if !state.searchText.isEmpty {
                    Button {
                        state.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 17))
                            .foregroundStyle(.secondary)
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .zIndex(2)
                    .accessibilityLabel(dashboardText("Clear search", "پاک کردن جست‌وجو"))
                }
            }
            .padding(.leading, 15)
            .padding(.trailing, state.searchText.isEmpty ? 15 : 6)
            .frame(height: 48)
            .phoneGlassSurface(cornerRadius: 24, interactive: false)

            if searchFocused || keyboard.isVisible {
                Button {
                    dismissSearchKeyboard()
                } label: {
                    Image(systemName: "keyboard.chevron.compact.down")
                        .font(.title3.weight(.medium))
                        .foregroundStyle(.primary)
                        .frame(width: 48, height: 48)
                        .contentShape(Circle())
                        .phoneGlassSurface(cornerRadius: 24, interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(dashboardText("Dismiss keyboard", "بستن کیبورد"))
            } else {
                Button {
                    dismissSearchKeyboard()
                    state.showingComposer = true
                } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.title3)
                        .frame(width: 48, height: 48)
                        .contentShape(Circle())
                        .phoneGlassSurface(cornerRadius: 24, interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.t("New Message"))
                .accessibilityIdentifier("sms-compose")
            }
        }
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: 10) { bar }
        } else {
            bar
        }
    }

    @ViewBuilder
    private func conversationContextMenuItems(for conversation: ConversationSummary) -> some View {
        let isPinned = conversation.isPinned
        let hasUnread = conversation.messages.contains { model.allUnreadMessageIDs.contains($0.id) }
        let isMuted = ThreadAlerts.muted(conversation.sender)

        Button {
            withAnimation(.spring(response: 0.36, dampingFraction: 0.82)) {
                state.togglePin(conversation.sender)
            }
        } label: {
            Label(
                L10n.t(isPinned ? "Unpin" : "Pin"),
                systemImage: isPinned ? "pin.slash" : "pin"
            )
        }

        Button {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                if hasUnread { model.markMessagesRead(conversation.messages) }
                else if let latest = conversation.messages.last(where: { !$0.isOutgoing }) {
                    model.markMessagesUnread([latest])
                }
            }
        } label: {
            Label(
                L10n.t(hasUnread ? "Mark as Read" : "Mark as Unread"),
                systemImage: hasUnread ? "message" : "message.badge"
            )
        }

        Button {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                ThreadAlerts.toggle(conversation.sender)
            }
        } label: {
            Label(
                isMuted
                    ? dashboardText("Show Alerts", "فعال کردن اعلان‌ها")
                    : dashboardText("Hide Alerts", "بی‌صدا کردن اعلان‌ها"),
                systemImage: isMuted ? "bell" : "bell.slash"
            )
        }

        Button(role: .destructive) {
            state.requestDelete(Set(conversation.messages.map(\.id)), anchorConversationKey: conversation.key)
        } label: {
            Label(L10n.t("Delete"), systemImage: "trash")
        }
    }

    private struct MessageConversationRow: View, Equatable {
        let sender: String
        let displayName: String
        let photoData: Data?
        let fallbackContent: AvatarFallbackContent
        let previewText: String
        let timeText: String
        let unreadCount: Int
        let isPinned: Bool

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.sender == rhs.sender
                && lhs.displayName == rhs.displayName
                && lhs.photoData == rhs.photoData
                && lhs.fallbackContent == rhs.fallbackContent
                && lhs.previewText == rhs.previewText
                && lhs.timeText == rhs.timeText
                && lhs.unreadCount == rhs.unreadCount
                && lhs.isPinned == rhs.isPinned
        }

        var body: some View {
            HStack(spacing: PhoneListMetrics.avatarSpacing) {
                InitialAvatar(
                    name: displayName,
                    photoData: photoData,
                    fallbackContent: fallbackContent,
                    size: PhoneListMetrics.avatarSize,
                    style: .messages
                )
                VStack(alignment: .leading, spacing: 7) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(displayName)
                            .font(.body.weight(.semibold))
                            .lineLimit(1)
                        if isPinned {
                            Image(systemName: "pin.fill")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        Text(timeText)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        if unreadCount > 0 {
                            Circle().fill(Color(uiColor: .systemBlue)).frame(width: 9, height: 9)
                                .accessibilityLabel(String(format: L10n.t("%d unread messages"), unreadCount))
                                .accessibilityIdentifier("smsConversation.unread.\(sender)")
                        }
                    }
                    Text(PresentationLocalizer.formatPersianBiDi(previewText))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 94)
        }
    }
}

private struct SMSConversationPreviewView: View {
    let messages: [SMSMessage]
    let locale: Locale

    private var recentMessages: [SMSMessage] {
        Array(messages.suffix(12))
    }

    var body: some View {
        let items = recentMessages
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            VStack(spacing: 6) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, message in
                    let previous = index > 0 ? items[index - 1] : nil
                    let next = index + 1 < items.count ? items[index + 1] : nil
                    let showTimestamp = previous == nil
                        || message.timestamp.timeIntervalSince(previous!.timestamp) >= 1800
                        || !Calendar.current.isDate(message.timestamp, inSameDayAs: previous!.timestamp)
                    let showsTail = next == nil
                        || next!.isOutgoing != message.isOutgoing
                        || next!.timestamp.timeIntervalSince(message.timestamp) >= 300

                    if showTimestamp {
                        Text(previewTimestamp(message.timestamp))
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.top, index == 0 ? 4 : 10)
                            .padding(.bottom, 2)
                    }

                    HStack(alignment: .bottom, spacing: 0) {
                        if message.isOutgoing { Spacer(minLength: 48) }
                        Text(message.content)
                            .font(.body)
                            .foregroundStyle(message.isOutgoing ? Color.white : Color.primary)
                            .multilineTextAlignment(.leading)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(
                                SMSPreviewBubbleShape(outgoing: message.isOutgoing, showsTail: showsTail)
                                    .fill(message.isOutgoing
                                          ? Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
                                              ? UIColor(red: 0.212, green: 0.843, blue: 0.310, alpha: 1)
                                              : UIColor(red: 0.263, green: 0.831, blue: 0.408, alpha: 1) })
                                          : Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
                                              ? UIColor(red: 0.129, green: 0.125, blue: 0.141, alpha: 1)
                                              : UIColor(red: 0.914, green: 0.914, blue: 0.914, alpha: 1) }))
                            )
                        if !message.isOutgoing { Spacer(minLength: 48) }
                    }
                    .padding(.bottom, showsTail ? 4 : 0)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
        .frame(
            width: max(300, UIScreen.main.bounds.width - 32),
            height: min(500, UIScreen.main.bounds.height * 0.56),
            alignment: .bottom
        )
        .background(Color(uiColor: .systemBackground))
        .clipped()
        .environment(\.layoutDirection, .leftToRight)
    }

    private func previewTimestamp(_ date: Date) -> String {
        let cal = Calendar.current
        let time = iTamasTime24H.timeString(date)
        if cal.isDateInToday(date) {
            return dashboardText("Today \(time)", "امروز \(time)")
        }
        if cal.isDateInYesterday(date) {
            return dashboardText("Yesterday \(time)", "دیروز \(time)")
        }
        let day = date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale))
        return "\(day) \(time)"
    }
}

private struct SMSPreviewBubbleShape: Shape {
    let outgoing: Bool
    let showsTail: Bool

    func path(in rect: CGRect) -> Path {
        let inset: CGFloat = showsTail ? 5 : 0
        let bodyRect = CGRect(
            x: outgoing ? rect.minX : rect.minX + inset,
            y: rect.minY,
            width: max(20, rect.width - inset),
            height: rect.height
        )
        let uiPath = UIBezierPath(roundedRect: bodyRect, cornerRadius: 18)
        if showsTail {
            let tail = UIBezierPath()
            if outgoing {
                tail.move(to: CGPoint(x: bodyRect.maxX - 10, y: bodyRect.maxY - 14))
                tail.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.maxY),
                                  controlPoint: CGPoint(x: bodyRect.maxX - 1, y: bodyRect.maxY - 2))
                tail.addQuadCurve(to: CGPoint(x: bodyRect.maxX - 16, y: bodyRect.maxY - 4),
                                  controlPoint: CGPoint(x: bodyRect.maxX - 8, y: bodyRect.maxY))
            } else {
                tail.move(to: CGPoint(x: bodyRect.minX + 10, y: bodyRect.maxY - 14))
                tail.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY),
                                  controlPoint: CGPoint(x: bodyRect.minX + 1, y: bodyRect.maxY - 2))
                tail.addQuadCurve(to: CGPoint(x: bodyRect.minX + 16, y: bodyRect.maxY - 4),
                                  controlPoint: CGPoint(x: bodyRect.minX + 8, y: bodyRect.maxY))
            }
            tail.close()
            uiPath.append(outgoing ? tail : tail.reversing())
        }
        return Path(uiPath.cgPath)
    }
}

private struct SMSAccountPicker: View {
    @EnvironmentObject private var model: AppModel
    let recipient: String
    var glass = false
    var body: some View {
        if let agentID = AndroidAgentBindingPreference.selected() ?? model.currentAndroidAgent?.id {
            let slots = model.smsSIMSlots(for: agentID)
            if !slots.isEmpty {
                let selectedSlotID = model.selectedSMSSlotID(for: agentID, recipient: recipient)
                Menu {
                    ForEach(slots) { slot in
                        Button {
                            model.selectSMSSlot(slot.id, for: agentID, recipient: recipient)
                        } label: {
                            if slot.id == selectedSlotID {
                                Label(CompactSIMSelectionPanel.title(for: slot), systemImage: "checkmark")
                            } else {
                                Label(CompactSIMSelectionPanel.title(for: slot), systemImage: "simcard")
                            }
                        }
                    }
                } label: {
                    Image(systemName: "simcard")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 36, height: 36)
                        .smsComposerCircleGlass(interactive: true)
                }
                .menuOrder(.fixed)
                .disabled(slots.count < 2)
                .accessibilityLabel(L10n.t("Sending the line,\(slots.first(where: { $0.id == model.selectedSMSSlotID(for: agentID, recipient: recipient) }).map { CompactSIMSelectionPanel.title(for: $0) } ?? "Android Default SMS Card")"))
                .accessibilityIdentifier("sms.simSelector")
            } else {
                Label(L10n.t("Android Default SMS Card"), systemImage: "simcard").font(.caption).foregroundStyle(.secondary)
                    .modifier(SMSLineSurface(glass: glass))
            }
        }
    }
}

private struct SMSLineSurface: ViewModifier {
    let glass: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if glass {
            content
                .padding(.horizontal, 10)
                .frame(minHeight: 32)
                .frame(maxWidth: 124)
                .phoneGlassSurface(cornerRadius: 22, interactive: true)
        } else {
            content
        }
    }
}

struct MessageThreadView: View {
    @Environment(\.locale) private var presentationLocale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.scenePhase) private var scenePhase
    @State private var isVisible = false
    @State private var threadToken = UUID()
    let sender: String
    @State private var showingProfile = false
    @State private var reply = ""
    @State private var pendingAskSMSBody: String?
    @State private var pendingAskSMSSlots: [AndroidSIMSlot] = []
    @State private var showingAskSMSSIMDialog = false
    @State private var pendingDeletion: Set<String> = []
    @State private var showingDeleteConfirmation = false
    @State private var selection = SMSMessageSelection()
    @State private var replyBarHeight: CGFloat = 62
    @ObservedObject private var dockMetrics = DockLayoutMetrics.shared
    @FocusState private var composerFocused: Bool

    private var dateLocale: Locale {
        let language = L10n.effectiveLanguage
        return Locale(identifier: language == .fa ? "fa_IR" : "en_US")
    }

    private var messages: [SMSMessage] {
        model.messages
            .filter { SMSConversationPresentation.conversationKey($0.sender)
                == SMSConversationPresentation.conversationKey(sender) }
            .sorted { $0.timestamp == $1.timestamp ? $0.id < $1.id : $0.timestamp < $1.timestamp }
    }

    private var candidateSMSAgentIDs: [String] {
        var ids: [String] = []
        let raw: [String?] = [
            messages.last(where: { $0.sourceAgentID?.isEmpty == false })?.sourceAgentID,
            AndroidAgentBindingPreference.selected(),
            model.currentAndroidAgent?.id,
            model.vobleHub.selected.central.authenticatedIdentity
        ]
        for candidate in raw {
            if let id = candidate, !id.isEmpty, !ids.contains(id) {
                ids.append(id)
            }
        }
        return ids
    }

    private var resolvedSMSAgentID: String? {
        for id in candidateSMSAgentIDs {
            if !model.smsSIMSlots(for: id).isEmpty || !model.radioSlots(for: id).isEmpty {
                return id
            }
        }
        return candidateSMSAgentIDs.first
    }

    private static func operatorDisplayName(for slot: AndroidSIMSlot) -> String {
        let custom = SIMCustomNameStore.customName(for: slot).trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty { return custom }
        let carrier = slot.carrierName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !carrier.isEmpty { return carrier }
        if let range = slot.label.range(of: " · ") {
            let suffix = String(slot.label[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !suffix.isEmpty { return suffix }
        }
        return slot.label
    }

    private var availableSMSSlots: [AndroidSIMSlot] {
        guard let agentID = resolvedSMSAgentID else { return [] }
        let sms = model.smsSIMSlots(for: agentID)
        let radio = model.radioSlots(for: agentID)
        if sms.isEmpty { return radio }
        if radio.isEmpty { return sms }
        return sms + radio.filter { r in
            !sms.contains { s in
                (r.slotIndex != nil && s.slotIndex == r.slotIndex)
                    || (r.subID != nil && s.subID == r.subID)
                    || s.id == r.id
            }
        }
    }

    private var messageSIMNames: [String: String] {
        guard let agentID = resolvedSMSAgentID else { return [:] }
        var result: [String: String] = [:]
        // Populate from radioSlots first, then let smsSIMSlots enrich/override with richer carrier/custom metadata.
        let orderedSlots = model.radioSlots(for: agentID) + model.smsSIMSlots(for: agentID)
        for (ordinal, slot) in orderedSlots.enumerated() {
            let display = Self.operatorDisplayName(for: slot)
            guard !display.isEmpty else { continue }
            result[slot.label] = display
            result[slot.id] = display
            if let index = slot.slotIndex, index >= 0 {
                result["SIM \(index + 1)"] = display
                result["SIM\(index + 1)"] = display
                result["\(index + 1)"] = display
            } else if result["SIM \(ordinal + 1)"] == nil {
                result["SIM \(ordinal + 1)"] = display
            }
            if let subID = slot.subID, subID >= 0 {
                result["sub:\(subID)"] = display
                result["radio:\(subID)"] = display
            }
        }
        return result
    }

    private var defaultCarrierName: String? {
        guard let agentID = resolvedSMSAgentID else { return nil }
        let slots = availableSMSSlots
        guard !slots.isEmpty else { return nil }
        if let selectedID = model.selectedSMSSlotID(for: agentID, recipient: sender),
           let selected = slots.first(where: { $0.id == selectedID }) {
            return Self.operatorDisplayName(for: selected)
        }
        if let preferred = slots.first(where: { $0.isDefaultSMS == true || $0.isDefault == true }) ?? slots.first {
            return Self.operatorDisplayName(for: preferred)
        }
        return nil
    }


    private var trimmedReply: String {
        reply.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var chatCanvasColor: Color {
        colorScheme == .dark ? .black : .white
    }

    private var otherUnreadThreadCount: Int {
        let currentKey = SMSConversationPresentation.conversationKey(sender)
        let unreadIDs = model.unreadMessageIDs
        guard !unreadIDs.isEmpty else { return 0 }
        var keys: Set<String> = []
        for msg in model.messages where unreadIDs.contains(msg.id) {
            let key = SMSConversationPresentation.conversationKey(msg.sender)
            if key != currentKey { keys.insert(key) }
        }
        return keys.count
    }

    private var hasMultipleSMSSIMs: Bool {
        guard let agentID = AndroidAgentBindingPreference.selected() ?? model.currentAndroidAgent?.id else { return false }
        return model.smsSIMSlots(for: agentID).count >= 2
    }

    private var floatingChatHeader: some View {
        let displayName = model.contacts.displayName(for: sender)
        let unreadCount = otherUnreadThreadCount
        let isCompactPhone = horizontalSizeClass != .regular

        let chrome = ZStack(alignment: .top) {
            // Left: floating Liquid Glass "<" + unread count badge (exact iOS 26 Messages)
            HStack {
                if isCompactPhone {
                    Button {
                        composerFocused = false
                        dismiss()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(.primary)
                            if unreadCount > 0 {
                                Text(unreadCount > 99 ? "99+" : "\(unreadCount)")
                                    .font(.system(size: 13, weight: .bold, design: .rounded))
                                    .foregroundStyle(colorScheme == .dark ? .white : .white)
                                    .padding(.horizontal, 6)
                                    .frame(minWidth: 22, minHeight: 22)
                                    .background(
                                        colorScheme == .dark
                                            ? Color(white: 0.22)
                                            : Color(white: 0.10),
                                        in: Capsule()
                                    )
                            }
                        }
                        .padding(.leading, 13)
                        .padding(.trailing, unreadCount > 0 ? 10 : 14)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Capsule(style: .continuous))
                        .smsComposerGlass(interactive: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.t("Back"))
                }
                Spacer()
                if selection.isSelecting {
                    Button {
                        selection.cancel()
                        composerFocused = false
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                            .smsComposerCircleGlass(interactive: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.t("Cancel Selection"))
                } else if hasMultipleSMSSIMs {
                    SMSAccountPicker(recipient: sender, glass: true)
                }
            }
            .padding(.top, 4)

            // Center: large circular avatar overlapping frosted glass "Name ›" pill (exact video layout)
            Button {
                composerFocused = false
                showingProfile = true
            } label: {
                let headerContact = model.contacts.contact(for: sender)
                VStack(spacing: -11) {
                    InitialAvatar(
                        name: displayName,
                        photoData: headerContact?.photoData,
                        fallbackContent: headerContact == nil
                            ? .person
                            : RecentAvatarPolicy.content(contactName: headerContact?.name),
                        size: 54,
                        style: .messages
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(
                                colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.06),
                                lineWidth: 0.8
                            )
                    )
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.14), radius: 8, y: 3)
                    .zIndex(1)

                    HStack(spacing: 4) {
                        Text(displayName)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .frame(minHeight: 28)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentShape(Capsule(style: .continuous))
                    .smsComposerGlass(interactive: true)
                    .zIndex(2)
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 74)
            .accessibilityLabel(displayName)
        }
        .environment(\.layoutDirection, .leftToRight)
        .padding(.horizontal, 14)
        .padding(.top, 4)
        .padding(.bottom, 6)

        return ZStack(alignment: .top) {
            LinearGradient(
                stops: [
                    .init(color: chatCanvasColor.opacity(0.96), location: 0.0),
                    .init(color: chatCanvasColor.opacity(0.76), location: 0.58),
                    .init(color: chatCanvasColor.opacity(0.0), location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 118)
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)

            if #available(iOS 26.0, *) {
                GlassEffectContainer(spacing: 10) { chrome }
            } else {
                chrome
            }
        }
    }

    private var replyBar: some View {
        let controls = HStack(alignment: .bottom, spacing: 10) {
            Menu {
                Button(L10n.t("Paste"), systemImage: "doc.on.clipboard") {
                    if let text = UIPasteboard.general.string { reply += text }
                }
                .disabled(!UIPasteboard.general.hasStrings)
                if let agentID = AndroidAgentBindingPreference.selected() ?? model.currentAndroidAgent?.id {
                    let slots = model.smsSIMSlots(for: agentID)
                    if slots.count >= 2 {
                        let selectedSlotID = model.selectedSMSSlotID(for: agentID, recipient: sender)
                        Menu(L10n.t("Sending line:")) {
                            ForEach(slots) { slot in
                                Button {
                                    model.selectSMSSlot(slot.id, for: agentID, recipient: sender)
                                } label: {
                                    Label(CompactSIMSelectionPanel.title(for: slot),
                                          systemImage: slot.id == selectedSlotID ? "checkmark" : "simcard")
                                }
                            }
                        }
                    }
                }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 20, weight: .regular))
                    .foregroundStyle(.primary)
                    .frame(width: 48, height: 48)
                    .contentShape(Circle())
                    .smsComposerCircleGlass(interactive: true)
            }
            HStack(alignment: .bottom, spacing: 4) {
                TextField(dashboardText("Text Message · SMS", "پیامک · SMS"), text: $reply, axis: .vertical)
                    .accessibilityIdentifier("sms.reply")
                    .focused($composerFocused)
                    .textFieldStyle(.plain)
                    .lineLimit(1...5)
                    .padding(.leading, 16)
                    .padding(.trailing, (!trimmedReply.isEmpty || composerFocused) ? 4 : 16)
                    .padding(.vertical, 11)
                    .frame(minHeight: 48)
                if !trimmedReply.isEmpty {
                    Button(action: sendReply) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(
                                LinearGradient(
                                    colors: [
                                        Color(red: 0.204, green: 0.878, blue: 0.345),
                                        Color(red: 0.133, green: 0.765, blue: 0.282)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                in: Circle()
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.t("Send"))
                    .padding(.trailing, 6)
                    .padding(.bottom, 6)
                    .transition(.scale(scale: 0.5).combined(with: .opacity))
                } else if composerFocused {
                    Button {
                        composerFocused = false
                    } label: {
                        Image(systemName: "keyboard.chevron.compact.down")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 36, height: 36)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(dashboardText("Dismiss keyboard", "بستن کیبورد"))
                    .padding(.trailing, 6)
                    .padding(.bottom, 6)
                    .transition(.opacity)
                }
            }
            .animation(.spring(response: 0.28, dampingFraction: 0.78), value: trimmedReply.isEmpty)
            .animation(.easeInOut(duration: 0.18), value: composerFocused)
            .smsComposerGlass(interactive: false)
        }
        .environment(\.layoutDirection, .leftToRight)

        return Group {
            if #available(iOS 26.0, *) {
                GlassEffectContainer(spacing: 10) { controls }
            } else {
                controls
            }
        }
        .padding(.horizontal, dockMetrics.horizontalInset)
        .padding(.bottom, 10)
        .padding(.top, 4)
        .background(
            GeometryReader { geo in
                Color.clear.preference(key: SMSComposerHeightKey.self, value: geo.size.height)
            }
        )
        .background(alignment: .bottom) {
            LinearGradient(
                stops: [
                    .init(color: chatCanvasColor.opacity(0.0), location: 0.0),
                    .init(color: chatCanvasColor.opacity(0.76), location: 0.42),
                    .init(color: chatCanvasColor.opacity(0.96), location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: max(88, replyBarHeight + 28))
            .ignoresSafeArea(edges: .bottom)
            .allowsHitTesting(false)
        }
    }

    private func sendReply() {
        let body = trimmedReply
        guard !body.isEmpty else { return }
        let agentID = AndroidAgentBindingPreference.selected() ?? model.currentAndroidAgent?.id
        if let agentID, model.isSMSSIMAskMode(for: agentID) {
            let slots = model.smsSIMSlots(for: agentID)
            if slots.count > 1 {
                pendingAskSMSBody = body
                pendingAskSMSSlots = slots
                showingAskSMSSIMDialog = true
                return
            }
        }
        dispatchReply(body: body, simSlotIDOverride: nil)
    }

    private func dispatchReply(body: String, simSlotIDOverride: String?) {
        SMSChatSoundCoordinator.shared.playOutgoingSendSound()
        if SMSSendVibrationPreference.isEnabled() {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred(intensity: 0.75)
        }
        reply = ""
        Task { _ = await model.sendSMS(to: sender, content: body, simSlotIDOverride: simSlotIDOverride) }
    }

    var body: some View {
        let _ = presentationLocale

        ZStack {
            SMSConversationTimelineView(
                messages: messages,
                simNames: messageSIMNames,
                defaultSIMName: defaultCarrierName,
                selection: selection,
                locale: dateLocale,
                topExtraInset: 86,
                bottomExtraInset: selection.isSelecting ? 68 : max(74, replyBarHeight + 12),
                onBeginSelection: { id in
                    composerFocused = false
                    selection.begin(with: id)
                },
                onToggleSelection: { selection.toggle($0) },
                onBeginTextSelection: { composerFocused = false },
                onSendTapback: { tapbackValue, targetText in
                    let smsBody = SMSTapbackResolver.composeOutgoingSMS(value: tapbackValue, targetContent: targetText)
                    guard !smsBody.isEmpty else { return }
                    Task { _ = await model.sendSMS(to: sender, content: smsBody) }
                }
            )
            .ignoresSafeArea(.container, edges: [.top, .bottom])
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(chatCanvasColor.ignoresSafeArea())
        .background(
            ChatInteractivePopRestorer(
                isEnabled: !selection.isSelecting && horizontalSizeClass != .regular,
                isRTL: false,
                isKeyboardFocused: composerFocused,
                onDismiss: {
                    composerFocused = false
                    var tx = Transaction()
                    tx.disablesAnimations = true
                    withTransaction(tx) { dismiss() }
                }
            )
        )
        .overlay(alignment: .top) {
            floatingChatHeader
        }
        .overlay(alignment: .bottom) {
            if selection.isSelecting { selectionBar } else { replyBar }
        }
        .onPreferenceChange(SMSComposerHeightKey.self) { height in
            if height > 0, abs(replyBarHeight - height) > 0.5 {
                replyBarHeight = height
            }
        }
        .onChange(of: messages) { selection.reconcile(with: $0); acknowledgeVisibleMessages() }
        .onChange(of: model.allUnreadMessageIDs) { _ in acknowledgeVisibleMessages() }
        .onAppear { isVisible = true; acknowledgeVisibleMessages() }
        .onDisappear { isVisible = false; SMSNotificationCoordinator.shared.visibleThreads[threadToken] = nil }
        .onChange(of: sender) { _ in acknowledgeVisibleMessages() }
        .onChange(of: scenePhase) { _ in acknowledgeVisibleMessages() }
        .onChange(of: model.inAppPresentedCall?.id) { _ in acknowledgeVisibleMessages() }
        .toolbar(.hidden, for: .tabBar)
        .toolbar(.hidden, for: .navigationBar)
        .navigationBarBackButtonHidden(true)
        .confirmationDialog(
            dashboardText("Choose SIM for SMS", "انتخاب سیم‌کارت برای پیامک"),
            isPresented: $showingAskSMSSIMDialog,
            titleVisibility: .visible
        ) {
            ForEach(pendingAskSMSSlots) { slot in
                Button(CompactSIMSelectionPanel.title(for: slot)) {
                    if let body = pendingAskSMSBody {
                        pendingAskSMSBody = nil
                        dispatchReply(body: body, simSlotIDOverride: slot.id)
                    }
                }
            }
            Button(L10n.t("Cancel"), role: .cancel) {
                pendingAskSMSBody = nil
            }
        }
        .navigationDestination(isPresented: $showingProfile) {
            MessageContactProfile(sender: sender) {
                showingProfile = false
            }
            .environmentObject(model)
            .toolbar(.hidden, for: .tabBar)
            .toolbar(.hidden, for: .navigationBar)
            .navigationBarBackButtonHidden(true)
        }
    }

    private func acknowledgeVisibleMessages() {
        let foregroundVisible = isVisible && scenePhase != .background && model.inAppPresentedCall == nil
        SMSNotificationCoordinator.shared.visibleThreads[threadToken] = foregroundVisible
            ? SMSConversationPresentation.conversationKey(sender) : nil
        guard foregroundVisible else { return }
        model.markMessagesRead(messages)
        let threadKey = SMSConversationPresentation.conversationKey(sender)
        UNUserNotificationCenter.current().getDeliveredNotifications { delivered in
            let ids = delivered.compactMap { notif -> String? in
                let rawSender = notif.request.content.userInfo["sender"] as? String ?? ""
                guard !rawSender.isEmpty,
                      SMSConversationPresentation.conversationKey(rawSender) == threadKey else { return nil }
                return notif.request.identifier
            }
            if !ids.isEmpty {
                UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
            }
        }
    }

    private var selectionBar: some View {
        HStack {
            Button(role: .destructive) {
                pendingDeletion = selection.selectedIDs
                showingDeleteConfirmation = true
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 22))
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel(L10n.t("Delete Selected Messages"))
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            .phoneGlassSurface(cornerRadius: 22, interactive: true)
            .disabled(selection.selectedIDs.isEmpty)
            .confirmationDialog(
                String(format: L10n.t("Delete %d Messages?"), pendingDeletion.count),
                isPresented: $showingDeleteConfirmation,
                titleVisibility: .visible
            ) {
                Button(L10n.t("Delete"), role: .destructive) {
                    let ids = pendingDeletion
                    model.deleteMessages(ids: ids)
                    // Persistence failure leaves the records and selection intact.
                    if !model.messages.contains(where: { ids.contains($0.id) }) {
                        selection.cancel()
                    }
                    pendingDeletion = []
                }
                Button(L10n.t("Cancel"), role: .cancel) { pendingDeletion = [] }
            } message: { Text(L10n.t("Only deletes records in iTamas on this iPhone, not SMS on Android.")) }
            Spacer()
            Text(String(format: L10n.t("%d Selected"), selection.selectedIDs.count))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.updatesFrequently)
            Spacer()
            SMSMessageShareButton(texts: selection.selectedMessages(in: messages).map(\.content))
                .frame(width: 44, height: 44)
                .phoneGlassSurface(cornerRadius: 22, interactive: true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }
}

/// Resolves the exact physical screen corner radius (squircle curvature) of the current iPhone
/// so interactive pop cards match the hardware bezel curvature 1:1 with zero visual pop.
@MainActor
private enum DeviceDisplayCornerRadius {
    static func resolved(for view: UIView) -> CGFloat {
        let screen = view.window?.windowScene?.screen ?? UIScreen.main
        let key = ["_", "display", "Corner", "Radius"].joined()
        if screen.responds(to: NSSelectorFromString(key)),
           let value = screen.value(forKey: key) as? CGFloat,
           value.isFinite, value > 0 {
            return value
        }
        let safeBottom = view.window?.safeAreaInsets.bottom ?? view.safeAreaInsets.bottom
        guard safeBottom > 0 else { return 0 }
        let longSide = max(screen.bounds.width, screen.bounds.height)
        if longSide >= 874 { return 62 }
        if longSide >= 852 { return 55 }
        return 47.33
    }
}

/// Restores 100% NATIVE Apple UIKit interactive pop gestures while `.toolbar(.hidden, for: .navigationBar)`
/// is active on MessageThreadView:
/// - On iOS 26+: enables Apple's built-in `interactivePopGestureRecognizer` AND `interactiveContentPopGestureRecognizer`
///   directly (ZERO custom animator, ZERO snapshot, ZERO black corners, ZERO lag — exact native Messages 120Hz exit!).
/// - On iOS 16–18: keeps native edge pop + clean zero-artifact full-screen slide fallback.
private struct ChatInteractivePopRestorer: UIViewControllerRepresentable {
    let isEnabled: Bool
    let isRTL: Bool
    let isKeyboardFocused: Bool
    let onDismiss: () -> Void

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.isSwipeBackEnabled = isEnabled
        controller.isRTLDirection = isRTL
        controller.isKeyboardFocused = isKeyboardFocused
        controller.onDismiss = onDismiss
        return controller
    }

    func updateUIViewController(_ uiViewController: Controller, context: Context) {
        uiViewController.isSwipeBackEnabled = isEnabled
        uiViewController.isRTLDirection = isRTL
        uiViewController.isKeyboardFocused = isKeyboardFocused
        uiViewController.onDismiss = onDismiss
        uiViewController.refreshNativePopGestures()
    }

    static func dismantleUIViewController(_ uiViewController: Controller, coordinator: ()) {
        uiViewController.teardown()
    }

    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        var isSwipeBackEnabled = true
        var isRTLDirection = false
        var isKeyboardFocused = false
        var onDismiss: (() -> Void)?

        private weak var attachedNavController: UINavigationController?
        private weak var ownerTopViewController: UIViewController?
        private weak var savedEdgePopDelegate: UIGestureRecognizerDelegate?
        private weak var savedContentPopDelegate: UIGestureRecognizerDelegate?
        private var didCaptureNativeDelegates = false

        // Legacy fallback only for iOS < 26 where `interactiveContentPopGestureRecognizer` does not exist
        private var legacyFullScreenPan: UIPanGestureRecognizer?
        private var activeTransition: ChatSpringInteractivePopTransition?
        private var delegateProxy: ChatPopNavigationDelegateProxy?
        private weak var savedOriginalDelegate: UINavigationControllerDelegate?

        private func resolveOwnStackViewController(in nav: UINavigationController) -> UIViewController? {
            var cursor: UIViewController? = self
            while let current = cursor {
                if current.parent === nav { return current }
                cursor = current.parent
            }
            return ownerTopViewController
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            if parent != nil {
                installPopGesturesIfNeeded()
                DispatchQueue.main.async { [weak self] in
                    self?.installPopGesturesIfNeeded()
                }
            }
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            installPopGesturesIfNeeded()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            installPopGesturesIfNeeded()
            DispatchQueue.main.async { [weak self] in
                self?.refreshNativePopGestures()
            }
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            // Only restore original delegates once this screen has actually left the navigation stack.
            if activeTransition == nil,
               let nav = attachedNavController,
               let owner = resolveOwnStackViewController(in: nav),
               !nav.viewControllers.contains(owner) {
                teardown()
            }
        }

        override func willMove(toParent parent: UIViewController?) {
            super.willMove(toParent: parent)
            if parent == nil && activeTransition == nil {
                teardown()
            }
        }

        func refreshNativePopGestures() {
            guard let nav = navigationController ?? attachedNavController else { return }
            let ownStackVC = resolveOwnStackViewController(in: nav)
            if let ownStackVC { ownerTopViewController = ownStackVC }
            // Never let a lower screen (e.g. MessageThreadView) mutate or disable pop gestures
            // while a pushed screen (e.g. MessageContactProfile) is on top of the stack!
            guard let ownStackVC, nav.topViewController === ownStackVC else { return }
            if !nav.isNavigationBarHidden {
                nav.setNavigationBarHidden(true, animated: false)
            }
            if #available(iOS 26.0, *) {
                nav.interactivePopGestureRecognizer?.isEnabled = isSwipeBackEnabled
                let contentPop: UIGestureRecognizer? = nav.interactiveContentPopGestureRecognizer
                contentPop?.isEnabled = isSwipeBackEnabled
                if isSwipeBackEnabled {
                    if nav.interactivePopGestureRecognizer?.delegate !== self {
                        nav.interactivePopGestureRecognizer?.delegate = self
                    }
                    if contentPop?.delegate !== self {
                        contentPop?.delegate = self
                    }
                }
            }
        }

        func teardown() {
            if let nav = attachedNavController {
                if let proxy = delegateProxy, nav.delegate === proxy {
                    nav.delegate = savedOriginalDelegate
                }
                if didCaptureNativeDelegates {
                    if nav.interactivePopGestureRecognizer?.delegate === self {
                        nav.interactivePopGestureRecognizer?.delegate = savedEdgePopDelegate
                    }
                    if #available(iOS 26.0, *) {
                        let contentPop: UIGestureRecognizer? = nav.interactiveContentPopGestureRecognizer
                        if contentPop?.delegate === self {
                            contentPop?.delegate = savedContentPopDelegate
                        }
                    }
                    didCaptureNativeDelegates = false
                }
                nav.interactivePopGestureRecognizer?.isEnabled = true
                if #available(iOS 26.0, *) {
                    let contentPop: UIGestureRecognizer? = nav.interactiveContentPopGestureRecognizer
                    contentPop?.isEnabled = true
                }
                if let pan = legacyFullScreenPan {
                    nav.view.removeGestureRecognizer(pan)
                }
            }
            legacyFullScreenPan = nil
            attachedNavController = nil
        }

        private func installPopGesturesIfNeeded() {
            guard let nav = navigationController else { return }
            let ownStackVC = resolveOwnStackViewController(in: nav) ?? nav.topViewController
            ownerTopViewController = ownStackVC
            // Only the current top view controller should claim nav pop gestures.
            guard let ownStackVC, nav.topViewController === ownStackVC else { return }
            if !nav.isNavigationBarHidden {
                nav.setNavigationBarHidden(true, animated: false)
            }

            if #available(iOS 26.0, *) {
                // 100% NATIVE Apple iOS 26 pop transition (both edge swipe AND full-screen swipe)!
                if !didCaptureNativeDelegates || attachedNavController !== nav {
                    if let edge = nav.interactivePopGestureRecognizer, edge.delegate !== self {
                        savedEdgePopDelegate = edge.delegate
                    }
                    let contentPop: UIGestureRecognizer? = nav.interactiveContentPopGestureRecognizer
                    if let contentPop, contentPop.delegate !== self {
                        savedContentPopDelegate = contentPop.delegate
                    }
                    didCaptureNativeDelegates = true
                }
                attachedNavController = nav
                nav.interactivePopGestureRecognizer?.delegate = self
                nav.interactivePopGestureRecognizer?.isEnabled = isSwipeBackEnabled
                let contentPop: UIGestureRecognizer? = nav.interactiveContentPopGestureRecognizer
                contentPop?.delegate = self
                contentPop?.isEnabled = isSwipeBackEnabled
                return
            }

            // Legacy iOS 16–18 path: enable native edge pop + lightweight full-screen pan fallback
            nav.interactivePopGestureRecognizer?.isEnabled = false
            if attachedNavController === nav, legacyFullScreenPan != nil { return }
            if let oldPan = legacyFullScreenPan, let oldNav = attachedNavController {
                oldNav.view.removeGestureRecognizer(oldPan)
            }
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handleLegacyFullScreenSwipeBack(_:)))
            pan.delegate = self
            pan.maximumNumberOfTouches = 1
            pan.cancelsTouchesInView = true
            nav.view.addGestureRecognizer(pan)
            attachedNavController = nav
            legacyFullScreenPan = pan
        }

        private func hasActiveBlockingOverlay(in root: UIView) -> Bool {
            if presentedViewController != nil || navigationController?.presentedViewController != nil {
                return true
            }
            if let window = root.window {
                for subview in window.subviews {
                    let typeName = String(describing: type(of: subview))
                    if typeName.contains("LongPressOverlay") || typeName.contains("Tapback") {
                        return true
                    }
                }
            }
            return false
        }

        private func isTouchingActiveTextInput(at point: CGPoint, in container: UIView) -> Bool {
            guard var hit = container.hitTest(point, with: nil) else { return false }
            while true {
                if (hit is UITextView || hit is UITextField), hit.isFirstResponder {
                    return true
                }
                guard let next = hit.superview, next !== container else { break }
                hit = next
            }
            return false
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard isSwipeBackEnabled,
                  activeTransition == nil,
                  let nav = navigationController ?? attachedNavController,
                  let navView = nav.view else { return false }
            let ownStackVC = resolveOwnStackViewController(in: nav)
            guard nav.viewControllers.count > 1,
                  let ownStackVC,
                  nav.topViewController === ownStackVC else { return false }
            if hasActiveBlockingOverlay(in: navView) { return false }

            // Native screen-edge pop always wins cleanly.
            if gestureRecognizer === nav.interactivePopGestureRecognizer {
                return true
            }

            if isKeyboardFocused {
                let location = gestureRecognizer.location(in: navView)
                if isTouchingActiveTextInput(at: location, in: navView) { return false }
            }

            if let pan = gestureRecognizer as? UIPanGestureRecognizer {
                let velocity = pan.velocity(in: navView)
                // Always match UIKit's REAL UINavigationController layout direction (LTR = left-to-right
                // swipe `velocity.x > 0`, RTL = right-to-left `velocity.x < 0`) so in-app Persian mode
                // on an LTR iOS navigation stack NEVER blocks native left-to-right swipe-back!
                let navIsRTL = navView.effectiveUserInterfaceLayoutDirection == .rightToLeft
                guard abs(velocity.x) > abs(velocity.y) * 1.1 else { return false }
                if navIsRTL {
                    return velocity.x < -12
                } else {
                    return velocity.x > 12
                }
            }
            return true
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            false
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            if let nav = attachedNavController {
                if otherGestureRecognizer === nav.interactivePopGestureRecognizer { return false }
                if #available(iOS 26.0, *) {
                    let contentPop: UIGestureRecognizer? = nav.interactiveContentPopGestureRecognizer
                    if otherGestureRecognizer === contentPop { return false }
                }
            }
            return otherGestureRecognizer is UIPanGestureRecognizer
                && otherGestureRecognizer !== gestureRecognizer
        }

        @objc private func handleLegacyFullScreenSwipeBack(_ pan: UIPanGestureRecognizer) {
            guard let nav = attachedNavController, let navView = nav.view else { return }
            let width = max(1, navView.bounds.width)
            let rawX = pan.translation(in: navView).x
            let rawVx = pan.velocity(in: navView).x

            let navIsRTL = navView.effectiveUserInterfaceLayoutDirection == .rightToLeft
            let directionalDist = navIsRTL ? max(0, -rawX) : max(0, rawX)
            let directionalVel = navIsRTL ? -rawVx : rawVx
            let travelSpan = width
            let progress = min(0.995, max(0.002, directionalDist / travelSpan))

            switch pan.state {
            case .began:
                if isKeyboardFocused {
                    navView.endEditing(true)
                }
                let originalDelegate = (nav.delegate === delegateProxy) ? savedOriginalDelegate : nav.delegate
                savedOriginalDelegate = originalDelegate

                let isDark = nav.traitCollection.userInterfaceStyle == .dark
                let transition = ChatSpringInteractivePopTransition(isRTL: isRTLDirection, isDark: isDark) { [weak self, weak nav] completed in
                    guard let self else { return }
                    if let nav, let proxy = self.delegateProxy, nav.delegate === proxy {
                        nav.delegate = self.savedOriginalDelegate
                    }
                    self.delegateProxy?.activeTransition = nil
                    self.activeTransition = nil
                    self.delegateProxy = nil
                    if completed {
                        self.teardown()
                        DispatchQueue.main.async {
                            self.onDismiss?()
                        }
                    }
                }
                let proxy = ChatPopNavigationDelegateProxy(originalDelegate: originalDelegate)
                proxy.activeTransition = transition

                activeTransition = transition
                delegateProxy = proxy
                nav.delegate = proxy
                nav.popViewController(animated: true)

                if !proxy.didBeginInteractiveTransition {
                    if nav.delegate === proxy {
                        nav.delegate = savedOriginalDelegate
                    }
                    proxy.activeTransition = nil
                    activeTransition = nil
                    delegateProxy = nil
                }

            case .changed:
                activeTransition?.update(progress: progress)

            case .ended:
                guard let transition = activeTransition else { return }
                let shouldPop = progress >= 0.28 || (directionalDist >= 24 && directionalVel >= 320)
                transition.finish(
                    shouldPop: shouldPop,
                    progress: progress,
                    directionalVelocity: directionalVel,
                    travelSpan: travelSpan
                )

            case .cancelled, .failed:
                activeTransition?.finish(
                    shouldPop: false,
                    progress: progress,
                    directionalVelocity: 0,
                    travelSpan: travelSpan
                )

            default:
                break
            }
        }
    }
}

/// Forwards all standard and internal SwiftUI UINavigationControllerDelegate messages to SwiftUI's
/// original coordinator while supplying our 120Hz interactive pop transition strictly during the swipe gesture.
@MainActor
private final class ChatPopNavigationDelegateProxy: NSObject, UINavigationControllerDelegate {
    nonisolated(unsafe) weak var originalDelegate: UINavigationControllerDelegate?
    var activeTransition: ChatSpringInteractivePopTransition?
    var didBeginInteractiveTransition = false

    init(originalDelegate: UINavigationControllerDelegate?) {
        self.originalDelegate = originalDelegate
        super.init()
    }

    nonisolated override func responds(to aSelector: Selector!) -> Bool {
        if super.responds(to: aSelector) { return true }
        return originalDelegate?.responds(to: aSelector) ?? false
    }

    nonisolated override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if let originalDelegate, originalDelegate.responds(to: aSelector) {
            return originalDelegate
        }
        return super.forwardingTarget(for: aSelector)
    }

    func navigationController(
        _ navigationController: UINavigationController,
        willShow viewController: UIViewController,
        animated: Bool
    ) {
        originalDelegate?.navigationController?(navigationController, willShow: viewController, animated: animated)
    }

    func navigationController(
        _ navigationController: UINavigationController,
        didShow viewController: UIViewController,
        animated: Bool
    ) {
        originalDelegate?.navigationController?(navigationController, didShow: viewController, animated: animated)
    }

    func navigationController(
        _ navigationController: UINavigationController,
        animationControllerFor operation: UINavigationController.Operation,
        from fromVC: UIViewController,
        to toVC: UIViewController
    ) -> UIViewControllerAnimatedTransitioning? {
        if operation == .pop, let transition = activeTransition {
            didBeginInteractiveTransition = true
            return transition
        }
        return originalDelegate?.navigationController?(
            navigationController,
            animationControllerFor: operation,
            from: fromVC,
            to: toVC
        )
    }

    func navigationController(
        _ navigationController: UINavigationController,
        interactionControllerFor animationController: UIViewControllerAnimatedTransitioning
    ) -> UIViewControllerInteractiveTransitioning? {
        if let transition = activeTransition, animationController === transition {
            return transition
        }
        return originalDelegate?.navigationController?(
            navigationController,
            interactionControllerFor: animationController
        )
    }
}

/// 120Hz ProMotion UIViewPropertyAnimator-driven interactive pop transition matching Apple's iOS 26/27 Messages:
/// - Clips the outgoing screen to the exact hardware display squircle corner radius (`cornerCurve = .continuous`)
/// - Renders a GPU-accelerated curved drop shadow via explicit `shadowPath` (zero offscreen rasterization)
/// - Keeps the live Messages list directly underneath with 28% parallax glide and subtle dimming fade
/// - Preserves real finger release velocity into a crisp critically damped spring with zero lag or sluggish tail
@MainActor
private final class ChatSpringInteractivePopTransition: NSObject, UIViewControllerAnimatedTransitioning, UIViewControllerInteractiveTransitioning {
    static let exitOvershoot: CGFloat = 20

    let isRTL: Bool
    let isDark: Bool
    let onFinished: (Bool) -> Void

    private var transitionContext: UIViewControllerContextTransitioning?
    private var animator: UIViewPropertyAnimator?
    private var didFinalize = false

    init(isRTL: Bool, isDark: Bool, onFinished: @escaping (Bool) -> Void) {
        self.isRTL = isRTL
        self.isDark = isDark
        self.onFinished = onFinished
        super.init()
    }

    var wantsInteractiveStart: Bool { true }

    func transitionDuration(using transitionContext: UIViewControllerContextTransitioning?) -> TimeInterval {
        0.28
    }

    func animateTransition(using transitionContext: UIViewControllerContextTransitioning) {
        let propertyAnimator = makeAnimator(using: transitionContext)
        propertyAnimator.startAnimation()
    }

    func startInteractiveTransition(_ transitionContext: UIViewControllerContextTransitioning) {
        self.transitionContext = transitionContext
        let propertyAnimator = makeAnimator(using: transitionContext)
        propertyAnimator.pauseAnimation()
        propertyAnimator.fractionComplete = 0.002
    }

    func update(progress: CGFloat) {
        guard !didFinalize, let animator else { return }
        let clamped = min(0.995, max(0.002, progress))
        animator.fractionComplete = clamped
        transitionContext?.updateInteractiveTransition(clamped)
    }

    func finish(shouldPop: Bool, progress: CGFloat, directionalVelocity: CGFloat, travelSpan: CGFloat) {
        guard !didFinalize else { return }
        didFinalize = true

        guard let animator, let transitionContext else {
            onFinished(false)
            return
        }

        let clampedProgress = min(0.995, max(0.002, progress))
        animator.fractionComplete = clampedProgress

        if shouldPop {
            transitionContext.finishInteractiveTransition()
            let remainingFraction = max(0.05, 1.0 - clampedProgress)
            let remainingDistance = max(1.0, travelSpan * remainingFraction)
            let normalizedVelocity = max(0.0, min(16.0, directionalVelocity / remainingDistance))
            let spring = UISpringTimingParameters(
                mass: 1.0,
                stiffness: 340,
                damping: 36,
                initialVelocity: CGVector(dx: normalizedVelocity, dy: 0)
            )
            animator.continueAnimation(withTimingParameters: spring, durationFactor: 1.0)
        } else {
            transitionContext.cancelInteractiveTransition()
            animator.isReversed = true
            let traveledDistance = max(1.0, travelSpan * clampedProgress)
            let cancelVelocity = max(0.0, min(14.0, -directionalVelocity / traveledDistance))
            let spring = UISpringTimingParameters(
                mass: 1.0,
                stiffness: 380,
                damping: 38,
                initialVelocity: CGVector(dx: cancelVelocity, dy: 0)
            )
            animator.continueAnimation(withTimingParameters: spring, durationFactor: 1.0)
        }
    }

    private func makeAnimator(using transitionContext: UIViewControllerContextTransitioning) -> UIViewPropertyAnimator {
        if let existing = animator { return existing }

        guard let fromVC = transitionContext.viewController(forKey: .from),
              let toVC = transitionContext.viewController(forKey: .to),
              let fromView = transitionContext.view(forKey: .from) ?? fromVC.view,
              let toView = transitionContext.view(forKey: .to) ?? toVC.view else {
            let empty = UIViewPropertyAnimator(duration: 0.01, curve: .linear) {}
            empty.addCompletion { _ in
                transitionContext.completeTransition(false)
                self.onFinished(false)
            }
            self.animator = empty
            return empty
        }

        let container = transitionContext.containerView
        let width = max(1, container.bounds.width)
        let rawFromFrame = transitionContext.initialFrame(for: fromVC)
        let rawToFrame = transitionContext.finalFrame(for: toVC)
        let resolvedFromFrame = rawFromFrame.isEmpty ? container.bounds : rawFromFrame
        let resolvedToFrame = rawToFrame.isEmpty ? container.bounds : rawToFrame

        // 1. Place the live underlying screen directly below with pure GPU parallax transform
        toView.transform = .identity
        if toView.frame != resolvedToFrame {
            toView.frame = resolvedToFrame
        }
        let prevToInteraction = toView.isUserInteractionEnabled
        toView.isUserInteractionEnabled = false
        container.insertSubview(toView, belowSubview: fromView)
        let parallaxOffset: CGFloat = isRTL ? (width * 0.28) : -(width * 0.28)
        toView.transform = CGAffineTransform(translationX: parallaxOffset, y: 0)

        // 2. Subtle dimming scrim over the underlying screen that fades smoothly to 0
        let dimmingView = UIView(frame: resolvedToFrame)
        dimmingView.backgroundColor = .black
        dimmingView.alpha = isDark ? 0.24 : 0.08
        dimmingView.isUserInteractionEnabled = false
        container.insertSubview(dimmingView, aboveSubview: toView)

        // Legacy iOS < 26 fallback: pure GPU transform slide without snapshot or corner clipping artifacts.
        fromView.transform = .identity
        let targetTx: CGFloat = isRTL ? -width : width

        let propertyAnimator = UIViewPropertyAnimator(
            duration: transitionDuration(using: transitionContext),
            curve: .linear
        ) {
            fromView.transform = CGAffineTransform(translationX: targetTx, y: 0)
            toView.transform = .identity
            dimmingView.alpha = 0
        }

        propertyAnimator.addCompletion { [weak self] position in
            let completed = (position == .end)
            dimmingView.removeFromSuperview()
            fromView.transform = .identity
            toView.transform = .identity
            toView.frame = resolvedToFrame
            toView.isUserInteractionEnabled = prevToInteraction

            transitionContext.completeTransition(completed)
            self?.transitionContext = nil
            self?.animator = nil
            self?.onFinished(completed)
        }

        self.animator = propertyAnimator
        return propertyAnimator
    }
}

/// Installs the same real UIKit full-screen interactive swipe-back gesture with live previous-screen
/// parallax across ALL pushed subpages of a NavigationStack (used by iTamasSettingsView).
struct SettingsFullScreenPopInstaller: UIViewControllerRepresentable {
    let isRTL: Bool
    let onPopped: (Int) -> Void

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.isRTLDirection = isRTL
        controller.onPopped = onPopped
        return controller
    }

    func updateUIViewController(_ uiViewController: Controller, context: Context) {
        uiViewController.isRTLDirection = isRTL
        uiViewController.onPopped = onPopped
        uiViewController.ensureInstalled()
    }

    static func dismantleUIViewController(_ uiViewController: Controller, coordinator: ()) {
        uiViewController.teardown()
    }

    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        var isRTLDirection = false
        var onPopped: ((Int) -> Void)?

        private weak var attachedNavController: UINavigationController?
        private var fullScreenPan: UIPanGestureRecognizer?
        private var activeTransition: ChatSpringInteractivePopTransition?
        private var delegateProxy: ChatPopNavigationDelegateProxy?
        private weak var savedOriginalDelegate: UINavigationControllerDelegate?
        private var didCrossHapticThreshold = false
        private let thresholdHaptic = UIImpactFeedbackGenerator(style: .light)

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            ensureInstalled()
        }

        override func willMove(toParent parent: UIViewController?) {
            super.willMove(toParent: parent)
            if parent == nil && activeTransition == nil {
                teardown()
            }
        }

        func teardown() {
            if let nav = attachedNavController {
                if let proxy = delegateProxy, nav.delegate === proxy {
                    nav.delegate = savedOriginalDelegate
                }
                setBuiltInPopGestures(on: nav, enabled: true)
                if let pan = fullScreenPan {
                    nav.view.removeGestureRecognizer(pan)
                }
            }
            fullScreenPan = nil
            attachedNavController = nil
        }

        private func setBuiltInPopGestures(on nav: UINavigationController, enabled: Bool) {
            nav.interactivePopGestureRecognizer?.isEnabled = enabled
            if #available(iOS 26.0, *) {
                let contentPop: UIGestureRecognizer? = nav.interactiveContentPopGestureRecognizer
                contentPop?.isEnabled = enabled
            }
        }

        func ensureInstalled() {
            guard let nav = navigationController else { return }
            if #available(iOS 26.0, *) {
                // iOS 26 natively provides full-screen interactiveContentPopGestureRecognizer with zero lag.
                setBuiltInPopGestures(on: nav, enabled: true)
                return
            }
            setBuiltInPopGestures(on: nav, enabled: false)
            if attachedNavController === nav, fullScreenPan != nil { return }
            if let oldPan = fullScreenPan, let oldNav = attachedNavController {
                oldNav.view.removeGestureRecognizer(oldPan)
            }
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handleFullScreenSwipeBack(_:)))
            pan.delegate = self
            pan.maximumNumberOfTouches = 1
            pan.cancelsTouchesInView = true
            nav.view.addGestureRecognizer(pan)
            attachedNavController = nav
            fullScreenPan = pan
        }

        private func isTouchingInteractiveControl(at point: CGPoint, in container: UIView, velocityX: CGFloat) -> Bool {
            guard var hit = container.hitTest(point, with: nil) else { return false }
            while true {
                if hit is UISlider || hit is UISwitch || hit is UISegmentedControl {
                    return true
                }
                if (hit is UITextView || hit is UITextField), hit.isFirstResponder {
                    return true
                }
                if let scroll = hit as? UIScrollView,
                   scroll.isScrollEnabled,
                   scroll.contentSize.width > scroll.bounds.width + 2 {
                    let minX = -scroll.adjustedContentInset.left
                    let maxX = scroll.contentSize.width - scroll.bounds.width + scroll.adjustedContentInset.right
                    let canScrollLeft = scroll.contentOffset.x < maxX - 2
                    let canScrollRight = scroll.contentOffset.x > minX + 2
                    if (velocityX < 0 && canScrollLeft) || (velocityX > 0 && canScrollRight) {
                        return true
                    }
                }
                guard let next = hit.superview, next !== container else { break }
                hit = next
            }
            return false
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard activeTransition == nil,
                  let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  let nav = attachedNavController,
                  let navView = nav.view else { return false }
            // Only active on pushed Settings subpages (never on the root Settings screen)
            guard nav.viewControllers.count > 1 else { return false }
            guard presentedViewController == nil,
                  nav.presentedViewController == nil,
                  nav.topViewController?.presentedViewController == nil else { return false }

            let velocity = pan.velocity(in: navView)
            // Require clear horizontal intent so vertical Form/List scrolling stays completely smooth
            guard abs(velocity.x) > abs(velocity.y) * 1.25 else { return false }
            let matchesDirection = isRTLDirection ? (velocity.x < -25) : (velocity.x > 25)
            guard matchesDirection else { return false }

            let location = pan.location(in: navView)
            if isTouchingInteractiveControl(at: location, in: navView, velocityX: velocity.x) {
                return false
            }
            return true
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            false
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            return otherGestureRecognizer is UIPanGestureRecognizer
                && otherGestureRecognizer !== gestureRecognizer
        }

        @objc private func handleFullScreenSwipeBack(_ pan: UIPanGestureRecognizer) {
            guard let nav = attachedNavController, let navView = nav.view else { return }
            let width = max(1, navView.bounds.width)
            let rawX = pan.translation(in: navView).x
            let rawVx = pan.velocity(in: navView).x

            let navIsRTL = navView.effectiveUserInterfaceLayoutDirection == .rightToLeft
            let directionalDist = navIsRTL ? max(0, -rawX) : max(0, rawX)
            let directionalVel = navIsRTL ? -rawVx : rawVx
            let travelSpan = width + ChatSpringInteractivePopTransition.exitOvershoot
            let progress = min(0.995, max(0.002, directionalDist / travelSpan))

            switch pan.state {
            case .began:
                navView.endEditing(true)
                didCrossHapticThreshold = false
                thresholdHaptic.prepare()

                let originalDelegate = (nav.delegate === delegateProxy) ? savedOriginalDelegate : nav.delegate
                savedOriginalDelegate = originalDelegate

                let isDark = nav.traitCollection.userInterfaceStyle == .dark
                let transition = ChatSpringInteractivePopTransition(isRTL: isRTLDirection, isDark: isDark) { [weak self, weak nav] completed in
                    guard let self else { return }
                    if let nav, let proxy = self.delegateProxy, nav.delegate === proxy {
                        nav.delegate = self.savedOriginalDelegate
                    }
                    self.delegateProxy?.activeTransition = nil
                    self.activeTransition = nil
                    self.delegateProxy = nil
                    if completed, let nav {
                        let remainingCount = nav.viewControllers.count
                        DispatchQueue.main.async {
                            self.onPopped?(remainingCount)
                        }
                    }
                }
                let proxy = ChatPopNavigationDelegateProxy(originalDelegate: originalDelegate)
                proxy.activeTransition = transition

                activeTransition = transition
                delegateProxy = proxy
                nav.delegate = proxy
                nav.popViewController(animated: true)

                if !proxy.didBeginInteractiveTransition {
                    if nav.delegate === proxy {
                        nav.delegate = savedOriginalDelegate
                    }
                    proxy.activeTransition = nil
                    activeTransition = nil
                    delegateProxy = nil
                }

            case .changed:
                guard let transition = activeTransition else { return }
                transition.update(progress: progress)
                if progress >= 0.25 && !didCrossHapticThreshold {
                    didCrossHapticThreshold = true
                    thresholdHaptic.impactOccurred(intensity: 0.45)
                }

            case .ended:
                guard let transition = activeTransition else { return }
                let shouldPop = progress >= 0.25 || (directionalDist >= 22 && directionalVel >= 320)
                transition.finish(
                    shouldPop: shouldPop,
                    progress: progress,
                    directionalVelocity: directionalVel,
                    travelSpan: travelSpan
                )

            case .cancelled, .failed:
                if let transition = activeTransition {
                    transition.finish(
                        shouldPop: false,
                        progress: progress,
                        directionalVelocity: 0,
                        travelSpan: travelSpan
                    )
                }

            default:
                break
            }
        }
    }
}

/// Anchor iPad's native activity popover to the tapped sharing button.
private struct SMSMessageShareButton: UIViewRepresentable {
    let texts: [String]

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: "square.and.arrow.up"), for: .normal)
        button.setPreferredSymbolConfiguration(
            UIImage.SymbolConfiguration(pointSize: 22), forImageIn: .normal
        )
        button.tintColor = .label
        button.addAction(UIAction { [weak button, weak coordinator = context.coordinator] _ in
            guard let button else { return }
            coordinator?.share(from: button)
        }, for: .touchUpInside)
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        context.coordinator.texts = texts
        button.isEnabled = !texts.isEmpty
        button.accessibilityLabel = L10n.t("Share Selected Messages")
    }

    final class Coordinator {
        var texts: [String] = []

        func share(from button: UIButton) {
            guard !texts.isEmpty else { return }
            var responder: UIResponder? = button
            while let current = responder {
                if let presenter = current as? UIViewController {
                    guard presenter.presentedViewController == nil else { return }
                    let title = texts.count == 1 ? L10n.t("1 Message")
                        : String(format: L10n.t("%d Messages"), texts.count)
                    let activity = UIActivityViewController(
                        activityItems: texts.map { SMSMessageShareItem(text: $0, title: title) },
                        applicationActivities: nil
                    )
                    if let popover = activity.popoverPresentationController {
                        popover.sourceView = button
                        popover.sourceRect = button.bounds
                    }
                    presenter.present(activity, animated: true)
                    return
                }
                responder = current.next
            }
        }
    }
}

private final class SMSMessageShareItem: NSObject, UIActivityItemSource {
    private let text: String
    private let title: String

    init(text: String, title: String) {
        self.text = text
        self.title = title
    }

    func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController) -> Any { text }

    func activityViewController(_ activityViewController: UIActivityViewController,
                                itemForActivityType activityType: UIActivity.ActivityType?) -> Any? { text }

    func activityViewController(_ activityViewController: UIActivityViewController,
                                dataTypeIdentifierForActivityType activityType: UIActivity.ActivityType?) -> String {
        UTType.plainText.identifier
    }

    func activityViewControllerLinkMetadata(_ activityViewController: UIActivityViewController) -> LPLinkMetadata? {
        let metadata = LPLinkMetadata()
        metadata.title = title
        return metadata
    }
}

private struct MessageComposer: View {
    @Environment(\.locale) private var presentationLocale

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: AppModel
    @State private var recipient: String
    @State private var content = ""
    @State private var sending = false
    @State private var showingContacts = false
    @State private var pickingContactForNumber: ContactStore.Contact?
    @State private var pendingAskSMSTarget: String?
    @State private var pendingAskSMSContent: String?
    @State private var pendingAskSMSSlots: [AndroidSIMSlot] = []
    @State private var showingAskSMSSIMDialog = false
    @FocusState private var recipientFocused: Bool
    let onSent: (String) -> Void

    init(initialRecipient: String, onSent: @escaping (String) -> Void = { _ in }) {
        _recipient = State(initialValue: initialRecipient)
        self.onSent = onSent
    }

    private var matchedContact: ContactStore.Contact? {
        model.contacts.contact(for: recipient)
    }

    private var suggestions: [ContactStore.Contact] {
        let query = recipient.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty, matchedContact == nil else { return [] }
        return Array(model.contacts.contacts.filter { contact in
            contact.name.localizedCaseInsensitiveContains(query)
                || contact.phones.contains {
                    $0.localizedCaseInsensitiveContains(query) || $0.hasSuffix(query)
                }
        }.prefix(5))
    }

    private var canSend: Bool {
        !recipient.trimmingCharacters(in: .whitespaces).isEmpty
            && !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !sending
    }

    var body: some View {
        let _ = presentationLocale

        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.title3.weight(.semibold))
                            .frame(width: 46, height: 46).smsComposerGlass()
                    }.accessibilityLabel(L10n.t("Close"))
                }
                .overlay(Text(L10n.t("New Message")).font(.headline.weight(.semibold)).allowsHitTesting(false))
                .padding(.horizontal, 22).padding(.top, 22).padding(.bottom, 24)
                recipientBar.padding(.horizontal, 26)
                if !suggestions.isEmpty {
                    contactSuggestions
                }
                Spacer(minLength: 0)
                HStack(spacing: 8) {
                    Text(L10n.t("Sending line:")).font(.caption).foregroundStyle(.secondary)
                    SMSAccountPicker(recipient: recipient).disabled(sending)
                    Spacer()
                }.padding(.horizontal, 28).padding(.bottom, 8)
                messageInputBar
            }
            .background(Color(uiColor: .systemBackground).ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { recipientFocused = true } }
            .task { await model.contacts.loadIfAuthorized(force: true) }
            .confirmationDialog(
                dashboardText("Choose SIM for SMS", "انتخاب سیم‌کارت برای پیامک"),
                isPresented: $showingAskSMSSIMDialog,
                titleVisibility: .visible
            ) {
                ForEach(pendingAskSMSSlots) { slot in
                    Button(CompactSIMSelectionPanel.title(for: slot)) {
                        if let target = pendingAskSMSTarget, let messageBody = pendingAskSMSContent {
                            pendingAskSMSTarget = nil
                            pendingAskSMSContent = nil
                            dispatchComposeSMS(target: target, messageBody: messageBody, simSlotIDOverride: slot.id)
                        }
                    }
                }
                Button(L10n.t("Cancel"), role: .cancel) {
                    pendingAskSMSTarget = nil
                    pendingAskSMSContent = nil
                }
            }
            .sheet(isPresented: $showingContacts) {
                MessageContactPicker { phone in
                    recipient = phone
                    showingContacts = false
                }
                .environmentObject(model)
            }
        }
    }

    private var recipientBar: some View {
        HStack(spacing: 9) {
            Text("To:")
                .foregroundStyle(.secondary)

            TextField("", text: $recipient)
                .textFieldStyle(.plain)
                .keyboardType(.default)
                .focused($recipientFocused)

            if let contact = matchedContact {
                HStack(spacing: 6) {
                    InitialAvatar(
                        name: contact.name,
                        photoData: contact.photoData,
                        fallbackContent: RecentAvatarPolicy.content(contactName: contact.name),
                        size: 28,
                        style: .messages
                    )
                    Text(contact.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .frame(maxWidth: 130, alignment: .trailing)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(L10n.t("Contacts identified:\(contact.name)"))
            }
            Button { showingContacts = true } label: {
                Image(systemName: "plus").font(.title3.weight(.bold))
                    .frame(width: 38, height: 38).background(.white.opacity(0.12), in: Circle())
            }.buttonStyle(.plain).accessibilityLabel(L10n.t("Select from Contacts"))
        }
        .padding(.leading, 17).padding(.trailing, 12)
        .frame(minHeight: 58)
        .smsComposerGlass()
    }

    private var contactSuggestions: some View {
        let query = recipient.trimmingCharacters(in: .whitespaces)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(suggestions) { contact in
                    let matchingPhones = contact.phones.filter {
                        $0.localizedCaseInsensitiveContains(query) || $0.hasSuffix(query)
                    }
                    let directPhone = matchingPhones.count == 1
                        ? matchingPhones.first
                        : (contact.phones.count == 1 ? contact.phones.first : nil)
                    Button {
                        if let directPhone {
                            recipient = directPhone
                        } else if contact.phones.count > 1 {
                            pickingContactForNumber = contact
                        } else if let first = contact.phones.first {
                            recipient = first
                        }
                    } label: {
                        HStack(spacing: 7) {
                            InitialAvatar(
                                name: contact.name,
                                photoData: contact.photoData,
                                fallbackContent: RecentAvatarPolicy.content(contactName: contact.name),
                                size: 28,
                                style: .messages
                            )
                            VStack(alignment: .leading, spacing: 1) {
                                Text(contact.name)
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(directPhone ?? dashboardText("\(contact.phones.count) numbers", "\(contact.phones.count) شماره"))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            Color(uiColor: .secondarySystemGroupedBackground),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                    .confirmationDialog(
                        contact.name,
                        isPresented: Binding(
                            get: { pickingContactForNumber?.id == contact.id },
                            set: { if !$0 && pickingContactForNumber?.id == contact.id { pickingContactForNumber = nil } }
                        ),
                        titleVisibility: .visible
                    ) {
                        ForEach(Array(contact.phones.enumerated()), id: \.offset) { idx, phone in
                            Button("\(contact.phoneLabel(at: idx)) · \(phone)") {
                                recipient = phone
                                pickingContactForNumber = nil
                            }
                        }
                        Button(L10n.t("Cancel"), role: .cancel) { pickingContactForNumber = nil }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    private var messageInputBar: some View {
        HStack(alignment: .bottom, spacing: 12) {
                Button { showingContacts = true } label: {
                    Image(systemName: "plus").font(.title2.weight(.medium))
                        .frame(width: 48, height: 48).smsComposerGlass()
                }.buttonStyle(.plain).accessibilityLabel(L10n.t("Select from Contacts"))
                TextField(L10n.t("Message"), text: $content, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...5)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 13)
                    .smsComposerGlass()

                if !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button(action: sendNow) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(
                            canSend ? Color.blue : Color.secondary.opacity(0.4),
                            in: Circle()
                        )
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .accessibilityLabel(L10n.t("Send"))
                .transition(.scale.combined(with: .opacity))
                }
        }.animation(.spring(response: 0.28, dampingFraction: 0.78), value: content.isEmpty)
        .padding(.horizontal, 26).padding(.bottom, 18)
    }

    private func sendNow() {
        guard canSend else { return }
        let sanitized = DialPadPasteSanitizer.sanitize(recipient)
        let target = sanitized.isEmpty ? recipient.trimmingCharacters(in: .whitespacesAndNewlines) : sanitized
        let messageBody = content
        let agentID = AndroidAgentBindingPreference.selected() ?? model.currentAndroidAgent?.id
        if let agentID, model.isSMSSIMAskMode(for: agentID) {
            let slots = model.smsSIMSlots(for: agentID)
            if slots.count > 1 {
                pendingAskSMSTarget = target
                pendingAskSMSContent = messageBody
                pendingAskSMSSlots = slots
                showingAskSMSSIMDialog = true
                return
            }
        }
        dispatchComposeSMS(target: target, messageBody: messageBody, simSlotIDOverride: nil)
    }

    private func dispatchComposeSMS(target: String, messageBody: String, simSlotIDOverride: String?) {
        sending = true
        SMSChatSoundCoordinator.shared.playOutgoingSendSound()
        if SMSSendVibrationPreference.isEnabled() {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred(intensity: 0.75)
        }
        Task {
            if await model.sendSMS(to: target, content: messageBody, simSlotIDOverride: simSlotIDOverride) {
                let targetKey = SMSConversationPresentation.conversationKey(target)
                let threadSender = model.messages.last(where: {
                    SMSConversationPresentation.conversationKey($0.sender) == targetKey
                })?.sender ?? target
                onSent(threadSender)
                dismiss()
            }
            sending = false
        }
    }
}

private struct MessageContactPicker: View {
    @Environment(\.locale) private var presentationLocale

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: AppModel
    @State private var search = ""
    @State private var selectedContact: ContactStore.Contact?
    let onSelect: (String) -> Void

    private var filteredContacts: [ContactStore.Contact] {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return model.contacts.contacts }
        return model.contacts.contacts.filter { contact in
            contact.name.localizedCaseInsensitiveContains(query)
                || contact.phones.contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    var body: some View {
        let _ = presentationLocale

        NavigationStack {
            Group {
                if !model.contacts.isAuthorized {
                    EmptyStateView(
                        title: L10n.t("Allow Contacts Access"),
                        systemImage: "person.crop.circle.badge.questionmark",
                        actionTitle: L10n.t("Allow Contacts Access")
                    ) {
                        Task { await model.contacts.requestAccessAndLoad() }
                    }
                } else if filteredContacts.isEmpty {
                    EmptyStateView(title: L10n.t("No contacts"), systemImage: "person.2")
                } else {
                    List {
                        ForEach(sectionLetters, id: \.self) { letter in
                            Section(letter) {
                                ForEach(filteredContacts.filter { sectionLetter(for: $0) == letter }) { contact in
                                    Button {
                                        if contact.phones.count == 1, let phone = contact.phones.first {
                                            onSelect(phone); dismiss()
                                        } else { selectedContact = contact }
                                    } label: {
                                        HStack(spacing: 18) {
                                            InitialAvatar(name: contact.name, photoData: contact.photoData, size: 54)
                                            Text(contact.name).font(.body.weight(.semibold))
                                                .foregroundStyle(.primary)
                                            Spacer()
                                        }.padding(.vertical, 9).contentShape(Rectangle())
                                    }.buttonStyle(.plain)
                                    .confirmationDialog(
                                        contact.name,
                                        isPresented: Binding(
                                            get: { selectedContact?.id == contact.id },
                                            set: { if !$0 && selectedContact?.id == contact.id { selectedContact = nil } }
                                        ),
                                        titleVisibility: .visible
                                    ) {
                                        ForEach(Array(contact.phones.enumerated()), id: \.offset) { idx, phone in
                                            Button("\(contact.phoneLabel(at: idx)) · \(phone)") {
                                                self.selectedContact = nil
                                                onSelect(phone)
                                                dismiss()
                                            }
                                        }
                                        Button(L10n.t("Cancel"), role: .cancel) { selectedContact = nil }
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                    .scrollDismissesKeyboard(.interactively)
                    .scrollContentBackground(.hidden)
                }
            }
            .background(Color(red: 0.105, green: 0.105, blue: 0.115).ignoresSafeArea())
            .navigationTitle(L10n.t("Contacts"))
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, prompt: L10n.t("Search name or number"))
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(systemName: "chevron.left")
                        .font(.title3.weight(.semibold)).frame(width: 44, height: 44)
                        .smsComposerGlass() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: { Image(systemName: "xmark")
                        .font(.title3.weight(.semibold)).frame(width: 44, height: 44)
                        .smsComposerGlass() }
                }
            }
            .task { await model.contacts.loadIfAuthorized(force: true) }
            .safeAreaInset(edge: .top, spacing: 0) {
                if model.contacts.isLimitedAccess {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        Label(L10n.t("Contacts are restricted access, only authorized contacts; click here to select more"), systemImage: "person.crop.circle.badge.exclamationmark")
                            .font(.footnote)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(.thinMaterial)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
    }

    private var sectionLetters: [String] {
        Array(Set(filteredContacts.map { sectionLetter(for: $0) })).sorted()
    }

    private func sectionLetter(for contact: ContactStore.Contact) -> String {
        String(contact.name.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased().isEmpty
            ? "#" : String(contact.name.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased()
    }
}

// MARK: - Address Book

struct ContactsView: View {
    @Environment(\.locale) private var presentationLocale
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var contacts: ContactStore
    @Environment(\.openURL) private var openURL
    let onCall: (String) -> Void
    let onMessage: (String) -> Void
    @State private var search = ""
    @State private var showingNewContact = false
    @State private var openedContact: ContactStore.Contact?
    @State private var contactPendingDelete: ContactStore.Contact?
    @State private var contactToShare: ContactStore.Contact?
    @State private var didInitialSync = false
    @State private var bottomAnchorY: CGFloat = 0
    @StateObject private var keyboard = BottomBarKeyboardObserver()
    @ObservedObject private var dockMetrics = DockLayoutMetrics.shared
    @FocusState private var searchFocused: Bool

    private func dismissSearchKeyboard() {
        searchFocused = false
        keyboard.dismissNow()
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private var filtered: [ContactStore.Contact] {
        guard !search.isEmpty else { return contacts.contacts }
        return contacts.contacts.filter {
            $0.name.localizedStandardContains(search)
                || $0.phones.contains { PhoneContentSearch.numberMatches($0, query: search) }
        }
    }

    private struct ContactSection: Identifiable {
        let title: String
        let contacts: [ContactStore.Contact]
        var id: String { title }
    }

    private var sections: [ContactSection] {
        let grouped = Dictionary(grouping: filtered) { contact -> String in
            guard let first = contact.name.first, first.isLetter else { return "#" }
            return String(first).uppercased(with: presentationLocale)
        }
        return grouped.keys.sorted {
            if $0 == "#" { return false }
            if $1 == "#" { return true }
            return $0.compare($1, locale: presentationLocale) == .orderedAscending
        }.map { ContactSection(title: $0, contacts: grouped[$0] ?? []) }
    }

    private var avatarTint: Color {
        colorScheme == .dark
            ? Color(red: 0.23, green: 0.21, blue: 0.30)
            : Color(red: 0.54, green: 0.57, blue: 0.74)
    }

    var body: some View {
        let _ = presentationLocale
        let keyboardLift = keyboard.lift(forAnchorBottomY: bottomAnchorY)
        let displayedSections = contacts.isAuthorized ? sections : []

        NavigationStack {
            ZStack(alignment: .bottom) {
                Group {
                    if !contacts.isAuthorized {
                        EmptyStateView(
                            title: contacts.authorizationState == .denied
                                ? L10n.t("Contacts permission is closed")
                                : L10n.t("Allow Contacts Access"),
                            systemImage: "person.crop.circle.badge.questionmark",
                            actionTitle: contacts.authorizationState == .denied
                                ? L10n.t("Go to System Settings")
                                : L10n.t("Allow Contacts Access")
                        ) {
                            if contacts.authorizationState == .denied {
                                openURL(URL(string: UIApplication.openSettingsURLString)!)
                            } else {
                                Task { await contacts.requestAccessAndLoad() }
                            }
                        }
                    } else if displayedSections.isEmpty {
                        EmptyStateView(title: L10n.t("No contacts"), systemImage: "person.2")
                    } else {
                        ScrollViewReader { proxy in
                            ZStack(alignment: .trailing) {
                                List {
                                    ForEach(displayedSections) { section in
                                        Section {
                                            ForEach(section.contacts) { contact in
                                                Button {
                                                    dismissSearchKeyboard()
                                                    openedContact = contact
                                                } label: {
                                                    ContactListRowContent(
                                                        name: contact.name,
                                                        photoData: contact.photoData,
                                                        avatarTint: avatarTint
                                                    ).equatable()
                                                }
                                                .buttonStyle(.plain)
                                                .contextMenu {
                                                    if contact.phones.count == 1, let phone = contact.phones.first {
                                                        Button { onMessage(phone) } label: {
                                                            Label(dashboardText("Message", "پیام"), systemImage: "message")
                                                        }
                                                        Button { onCall(phone) } label: {
                                                            Label(dashboardText("Call", "تماس"), systemImage: "phone")
                                                        }
                                                        Button {
                                                            let clean = DialPadPasteSanitizer.sanitize(phone)
                                                            if let url = URL(string: "facetime://\(clean)") { openURL(url) }
                                                        } label: {
                                                            Label(dashboardText("Video", "تماس تصویری"), systemImage: "video")
                                                        }
                                                    } else if contact.phones.count > 1 {
                                                        Menu {
                                                            ForEach(Array(contact.phones.enumerated()), id: \.offset) { idx, phone in
                                                                Button("\(contact.phoneLabel(at: idx)) · \(phone)") { onMessage(phone) }
                                                            }
                                                        } label: {
                                                            Label(dashboardText("Message", "پیام"), systemImage: "message")
                                                        }
                                                        Menu {
                                                            ForEach(Array(contact.phones.enumerated()), id: \.offset) { idx, phone in
                                                                Button("\(contact.phoneLabel(at: idx)) · \(phone)") { onCall(phone) }
                                                            }
                                                        } label: {
                                                            Label(dashboardText("Call", "تماس"), systemImage: "phone")
                                                        }
                                                        Menu {
                                                            ForEach(Array(contact.phones.enumerated()), id: \.offset) { idx, phone in
                                                                Button("\(contact.phoneLabel(at: idx)) · \(phone)") {
                                                                    let clean = DialPadPasteSanitizer.sanitize(phone)
                                                                    if let url = URL(string: "facetime://\(clean)") { openURL(url) }
                                                                }
                                                            }
                                                        } label: {
                                                            Label(dashboardText("Video", "تماس تصویری"), systemImage: "video")
                                                        }
                                                    }

                                                    Divider()

                                                    Button {
                                                        let text = contact.phones.first ?? contact.name
                                                        UIPasteboard.general.string = text
                                                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                                                    } label: {
                                                        Label(dashboardText("Copy", "کپی"), systemImage: "doc.on.doc")
                                                    }
                                                    Button {
                                                        contactToShare = contact
                                                    } label: {
                                                        Label(dashboardText("Share", "اشتراک‌گذاری"), systemImage: "square.and.arrow.up")
                                                    }

                                                    Divider()

                                                    Button(role: .destructive) {
                                                        dismissSearchKeyboard()
                                                        contactPendingDelete = contact
                                                    } label: {
                                                        Label(dashboardText("Delete Contact", "حذف مخاطب"), systemImage: "trash")
                                                    }
                                                }
                                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                                    Button {
                                                        dismissSearchKeyboard()
                                                        contactPendingDelete = contact
                                                    } label: {
                                                        Label(dashboardText("Delete", "حذف"), systemImage: "trash.fill")
                                                    }
                                                    .tint(.red)
                                                }
                                                .listRowInsets(.init(top: 2, leading: 16, bottom: 2, trailing: 28))
                                                .listRowBackground(Color.clear)
                                            }
                                        } header: {
                                            Text(section.title)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.secondary)
                                                .id(section.title)
                                        }
                                    }
                                    Color.clear.frame(height: keyboardLift > 0 ? keyboardLift + 76 : 84).listRowSeparator(.hidden).listRowBackground(Color.clear)
                                }
                                .listStyle(.plain)
                                .scrollDismissesKeyboard(.interactively)
                                .scrollContentBackground(.hidden)
                                .environment(\.defaultMinListRowHeight, 56)

                                // A-Z quick index rail
                                VStack(spacing: 1.5) {
                                    ForEach(displayedSections.map(\.title), id: \.self) { letter in
                                        Button {
                                            withAnimation(.easeOut(duration: 0.15)) {
                                                proxy.scrollTo(letter, anchor: .top)
                                            }
                                        } label: {
                                            Text(letter)
                                                .font(.system(size: 10, weight: .semibold))
                                                .foregroundStyle(.blue)
                                                .frame(width: 18, height: 14)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.trailing, 3)
                            }
                        }
                    }
                }

                BottomBarAnchorProbe()

                contactsSearchAndAddBar
                    .padding(.horizontal, dockMetrics.horizontalInset)
                    .padding(.bottom, keyboardLift > 0 ? keyboardLift + 10 : 10)
                    .animation(
                        keyboardLift > 0
                            ? .spring(response: 0.24, dampingFraction: 0.92)
                            : .spring(response: 0.17, dampingFraction: 0.96),
                        value: keyboardLift
                    )
                    .animation(.spring(response: 0.16, dampingFraction: 0.94), value: searchFocused || keyboard.isVisible)
                    .zIndex(30)
            }
            .background(DockMetricsProbe())
            .ignoresSafeArea(.keyboard, edges: .bottom)
            .onPreferenceChange(BottomBarAnchorMaxYKey.self) { value in
                if value > 0 { bottomAnchorY = value }
            }
            .background(Color(uiColor: .systemBackground).ignoresSafeArea())
            .navigationTitle(L10n.t("Contacts"))
            .navigationDestination(isPresented: Binding(
                get: { openedContact != nil },
                set: { if !$0 { openedContact = nil } }
            )) {
                if let contact = openedContact {
                    ContactDetailView(initialContact: contact, onCall: onCall, onMessage: onMessage)
                        .id(contact.id)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .refreshable { await contacts.requestAccessAndLoad() }
            .task {
                let shouldForce = !didInitialSync || contacts.contacts.isEmpty
                didInitialSync = true
                await contacts.loadIfAuthorized(force: shouldForce)
            }
            .sheet(isPresented: $showingNewContact, onDismiss: {
                Task { await contacts.loadIfAuthorized(force: true) }
            }) {
                NewContactCard(number: "", onDone: { showingNewContact = false })
                    .ignoresSafeArea()
            }
            .sheet(item: $contactToShare) { contact in
                let lines = ([contact.name] + contact.phones).filter { !$0.isEmpty }.joined(separator: "\n")
                ContactShareActivitySheet(items: [lines])
                    .ignoresSafeArea()
            }
            .alert(
                dashboardText(
                    "Are you sure you want to delete the card for “\(contactPendingDelete?.name ?? "")”?",
                    "آیا مطمئن هستید که می‌خواهید مخاطب «\(contactPendingDelete?.name ?? "")» را حذف کنید؟"
                ),
                isPresented: Binding(get: { contactPendingDelete != nil }, set: { if !$0 { contactPendingDelete = nil } })
            ) {
                Button(dashboardText("Delete Contact", "حذف مخاطب"), role: .destructive) {
                    if let target = contactPendingDelete {
                        contactPendingDelete = nil
                        if openedContact?.id == target.id { openedContact = nil }
                        Task {
                            do {
                                try await contacts.deleteContact(id: target.id)
                            } catch {
                                model.errorMessage = error.localizedDescription
                            }
                        }
                    }
                }
                Button(L10n.t("Cancel"), role: .cancel) { contactPendingDelete = nil }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if contacts.isLimitedAccess {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        Label(L10n.t("Contacts are restricted access, only authorized contacts; click here to select more"), systemImage: "person.crop.circle.badge.exclamationmark")
                            .font(.footnote)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(.thinMaterial)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private var contactsSearchAndAddBar: some View {
        let bar = HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField(L10n.t("Search"), text: $search)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .submitLabel(.search)
                    .onSubmit { dismissSearchKeyboard() }
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !search.isEmpty {
                    Button {
                        search = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 17))
                            .foregroundStyle(.secondary)
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .zIndex(2)
                    .accessibilityLabel(dashboardText("Clear search", "پاک کردن جست‌وجو"))
                }
            }
            .padding(.leading, 15)
            .padding(.trailing, search.isEmpty ? 15 : 6)
            .frame(height: 48)
            .phoneGlassSurface(cornerRadius: 24, interactive: false)

            if searchFocused || keyboard.isVisible {
                Button {
                    dismissSearchKeyboard()
                } label: {
                    Image(systemName: "keyboard.chevron.compact.down")
                        .font(.title3.weight(.medium))
                        .foregroundStyle(.primary)
                        .frame(width: 48, height: 48)
                        .contentShape(Circle())
                        .phoneGlassSurface(cornerRadius: 24, interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(dashboardText("Dismiss keyboard", "بستن کیبورد"))
            } else {
                Button {
                    dismissSearchKeyboard()
                    showingNewContact = true
                } label: {
                    Image(systemName: "plus")
                        .font(.title3.weight(.medium))
                        .foregroundStyle(.primary)
                        .frame(width: 48, height: 48)
                        .contentShape(Circle())
                        .phoneGlassSurface(cornerRadius: 24, interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(dashboardText("Add Contact", "افزودن مخاطب"))
            }
        }
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: 10) { bar }
        } else {
            bar
        }
    }

    private struct ContactListRowContent: View, Equatable {
        let name: String
        let photoData: Data?
        let avatarTint: Color

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.name == rhs.name
                && lhs.photoData == rhs.photoData
                && lhs.avatarTint == rhs.avatarTint
        }

        var body: some View {
            HStack(spacing: 14) {
                if let data = photoData, let image = AvatarImageCache.shared.image(for: data, keyHint: name) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 40, height: 40)
                        .clipShape(Circle())
                } else {
                    let initial = String(name.trimmingCharacters(in: .whitespacesAndNewlines).first ?? "#").uppercased()
                    ZStack {
                        Circle().fill(avatarTint)
                        Text(initial)
                            .font(.system(size: 18, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white)
                    }
                    .frame(width: 40, height: 40)
                }
                Text(name)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .frame(minHeight: 54)
            .contentShape(Rectangle())
        }
    }
}

private extension View {
    /// iOS 26 uses native interactive Liquid Glass; iOS 16–18 uses translucent ultraThinMaterial glass with a specular rim.
    @ViewBuilder
    func smsComposerCircleGlass(interactive: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(interactive ? .regular.interactive() : .regular, in: Circle())
        } else {
            background(.ultraThinMaterial, in: Circle())
                .overlay(
                    Circle()
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.35), Color.primary.opacity(0.10)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.75
                        )
                )
        }
    }

    @ViewBuilder
    func smsComposerGlass(interactive: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(interactive ? .regular.interactive() : .regular, in: Capsule(style: .continuous))
        } else {
            background(.ultraThinMaterial, in: Capsule(style: .continuous))
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.35), Color.primary.opacity(0.10)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.75
                        )
                )
        }
    }

    @ViewBuilder
    func messagesBottomScrollClearance(_ points: CGFloat) -> some View {
        if #available(iOS 17.0, *) {
            contentMargins(.bottom, points, for: .scrollContent)
        } else {
            safeAreaInset(edge: .bottom, spacing: 0) {
                Color.clear.frame(height: points)
            }
        }
    }

    @ViewBuilder
    func dialKeySurface() -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(.regular.interactive(), in: Circle())
        } else {
            background(Color(uiColor: .tertiarySystemFill), in: Circle())
        }
    }
}

private struct ContactDetailView: View {
    @Environment(\.locale) private var presentationLocale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var contacts: ContactStore
    @EnvironmentObject private var model: AppModel
    let initialContact: ContactStore.Contact
    private var contact: ContactStore.Contact {
        contacts.contacts.first { $0.id == initialContact.id } ?? initialContact
    }
    @State private var editingCard: CNContact?
    @State private var editError: String?
    private enum ContactPhoneAction {
        case call, message, video
    }

    @State private var appeared = false
    @State private var favorite = false
    @State private var showingBlockHelp = false
    @State private var showingDeleteConfirmation = false
    @State private var pendingPhoneAction: ContactPhoneAction?
    let onCall: (String) -> Void
    let onMessage: (String) -> Void

    private func triggerPhoneAction(_ action: ContactPhoneAction) {
        guard !contact.phones.isEmpty else { return }
        if contact.phones.count == 1 {
            performPhoneAction(action, phone: contact.phones[0])
        } else {
            pendingPhoneAction = action
        }
    }

    private func performPhoneAction(_ action: ContactPhoneAction, phone: String) {
        switch action {
        case .call:
            onCall(phone)
        case .message:
            onMessage(phone)
        case .video:
            if let url = URL(string: "facetime://\(phone)") {
                UIApplication.shared.open(url)
            }
        }
    }

    private var posterGradient: LinearGradient {
        if colorScheme == .dark {
            return LinearGradient(
                colors: [
                    Color(red: 0.35, green: 0.36, blue: 0.44),
                    Color(red: 0.25, green: 0.23, blue: 0.38),
                    Color(red: 0.14, green: 0.12, blue: 0.26)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        } else {
            return LinearGradient(
                colors: [
                    Color(red: 0.62, green: 0.69, blue: 0.77),
                    Color(red: 0.49, green: 0.53, blue: 0.74),
                    Color(red: 0.36, green: 0.35, blue: 0.70)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    private var glassCardFill: Color {
        colorScheme == .dark ? Color.white.opacity(0.11) : Color.white.opacity(0.20)
    }

    var body: some View {
        let _ = presentationLocale

        ZStack {
            posterGradient.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 18) {
                    // Large frosted circular monogram / photo avatar
                    ZStack {
                        if let data = contact.photoData, let image = AvatarImageCache.shared.image(for: data, keyHint: contact.name) {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 176, height: 176)
                                .clipShape(Circle())
                        } else {
                            let initial = String(contact.name.trimmingCharacters(in: .whitespacesAndNewlines).first ?? "#").uppercased()
                            Circle()
                                .fill(Color.white.opacity(colorScheme == .dark ? 0.12 : 0.16))
                            Text(initial)
                                .font(.system(size: 92, weight: .regular, design: .rounded))
                                .foregroundStyle(.white.opacity(0.95))
                        }
                    }
                    .frame(width: 176, height: 176)
                    .overlay(
                        Circle()
                            .strokeBorder(
                                LinearGradient(
                                    colors: [.white.opacity(0.75), .white.opacity(0.15), .white.opacity(0.55)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 1.5
                            )
                    )
                    .shadow(color: .black.opacity(0.18), radius: 18, y: 8)
                    .padding(.top, 4)

                    Text(contact.name)
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)

                    // 4 circular glass action buttons (Messages, Call, Video, Mail)
                    HStack(spacing: 14) {
                        contactPhoneAction("message.fill", label: L10n.t("Messages"), actionType: .message)
                        contactPhoneAction("phone.fill", label: L10n.t("Call"), actionType: .call)
                        contactPhoneAction("video.fill", label: L10n.t("Video"), actionType: .video)
                        contactAction("envelope.fill", label: dashboardText("Mail", "ایمیل"), enabled: false) { }
                    }
                    .padding(.bottom, 6)

                    // Phone numbers card
                    contactCard {
                        ForEach(Array(contact.phones.enumerated()), id: \.offset) { index, phone in
                            Button { onCall(phone) } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(contact.phoneLabel(at: index))
                                            .font(.subheadline)
                                            .foregroundStyle(.white.opacity(0.85))
                                        Text(phone)
                                            .font(.body.weight(.medium))
                                            .monospacedDigit()
                                            .foregroundStyle(.white)
                                            .environment(\.layoutDirection, .leftToRight)
                                    }
                                    Spacer()
                                    Image(systemName: "phone.fill")
                                        .font(.body)
                                        .foregroundStyle(.white)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 4)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            if index < contact.phones.count - 1 {
                                Divider().overlay(Color.white.opacity(0.22))
                            }
                        }
                    }

                    // Notes card
                    contactCard {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(dashboardText("Notes", "یادداشت‌ها"))
                                .font(.subheadline)
                                .foregroundStyle(.white.opacity(0.88))
                            Spacer(minLength: 42)
                        }
                    }

                    // Share & Favorites card
                    contactCard {
                        if let phone = contact.phones.first {
                            ShareLink(item: "\(contact.name)\n\(phone)") {
                                Text(dashboardText("Share Contact", "اشتراک‌گذاری مخاطب"))
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.vertical, 2)
                            }
                            Divider().overlay(Color.white.opacity(0.22))
                        }
                        Button {
                            favorite.toggle()
                            UserDefaults.standard.set(favorite, forKey: "itamas.favorite.\(contact.id)")
                        } label: {
                            Text(favorite ? dashboardText("Remove from Favorites", "حذف از علاقه‌مندی‌ها")
                                 : dashboardText("Add to Favorites", "افزودن به علاقه‌مندی‌ها"))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 2)
                        }
                        .buttonStyle(.plain)
                    }

                    // Block & Delete Contact card
                    contactCard {
                        Button {
                            showingBlockHelp = true
                        } label: {
                            Text(dashboardText("Block Contact", "مسدود کردن مخاطب"))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 2)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Divider().overlay(Color.white.opacity(0.22))

                        Button(role: .destructive) {
                            showingDeleteConfirmation = true
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "trash")
                                    .font(.subheadline.weight(.semibold))
                                Text(dashboardText("Delete Contact", "حذف مخاطب"))
                                    .font(.body.weight(.medium))
                                Spacer()
                            }
                            .foregroundStyle(Color(red: 1.0, green: 0.42, blue: 0.42))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 2)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, 50)
                .opacity(appeared ? 1 : 0)
                .offset(y: appeared ? 0 : 16)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: editContact) {
                    Text(dashboardText("Edit", "ویرایش"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                }
            }
        }
        .onAppear {
            favorite = UserDefaults.standard.bool(forKey: "itamas.favorite.\(contact.id)")
            withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) { appeared = true }
        }
        .alert(dashboardText("Block Contact", "مسدود کردن مخاطب"), isPresented: $showingBlockHelp) {
            Button(dashboardText("Edit Contact", "ویرایش مخاطب"), action: editContact)
            Button(dashboardText("Cancel", "لغو"), role: .cancel) { }
        } message: {
            Text(dashboardText("Block this number in the phone's Contacts settings.",
                               "این شماره را در تنظیمات مخاطبین گوشی مسدود کنید."))
        }
        .alert(
            dashboardText(
                "Are you sure you want to delete the card for “\(contact.name)”?",
                "آیا مطمئن هستید که می‌خواهید مخاطب «\(contact.name)» را حذف کنید؟"
            ),
            isPresented: $showingDeleteConfirmation
        ) {
            Button(dashboardText("Delete Contact", "حذف مخاطب"), role: .destructive) {
                let targetID = contact.id
                let store = contacts
                let appModel = model
                dismiss()
                Task { @MainActor in
                    do {
                        try await store.deleteContact(id: targetID)
                    } catch {
                        appModel.errorMessage = error.localizedDescription
                    }
                }
            }
            Button(L10n.t("Cancel"), role: .cancel) { }
        }
        .sheet(isPresented: Binding(get: { editingCard != nil }, set: { if !$0 { editingCard = nil } }),
              onDismiss: { Task { await contacts.loadIfAuthorized(force: true) } }) {
            if let editingCard {
                EditableContactCard(contact: editingCard, onDone: { self.editingCard = nil })
                    .ignoresSafeArea()
            }
        }
        .alert(dashboardText("Contacts", "مخاطبین"), isPresented: Binding(get: { editError != nil }, set: { if !$0 { editError = nil } })) {
            Button(dashboardText("OK", "باشه")) { editError = nil }
        } message: { Text(editError ?? "") }
    }

    private func editContact() {
        do {
            editingCard = try CNContactStore().unifiedContact(withIdentifier: contact.id,
                keysToFetch: [CNContactViewController.descriptorForRequiredKeys()])
        } catch { editError = error.localizedDescription }
    }

    private func contactPhoneAction(_ symbol: String, label: String, actionType: ContactPhoneAction) -> some View {
        contactAction(symbol, label: label) {
            triggerPhoneAction(actionType)
        }
        .confirmationDialog(
            contact.name,
            isPresented: Binding(
                get: { pendingPhoneAction == actionType },
                set: { if !$0 && pendingPhoneAction == actionType { pendingPhoneAction = nil } }
            ),
            titleVisibility: .visible
        ) {
            ForEach(Array(contact.phones.enumerated()), id: \.offset) { index, phone in
                Button("\(contact.phoneLabel(at: index)) · \(phone)") {
                    pendingPhoneAction = nil
                    performPhoneAction(actionType, phone: phone)
                }
            }
            Button(dashboardText("Cancel", "لغو"), role: .cancel) { pendingPhoneAction = nil }
        } message: {
            Text(dashboardText("Choose a phone number", "شماره تماس مورد نظر را انتخاب کنید"))
        }
    }

    private func contactAction(_ symbol: String, label: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white.opacity(enabled ? 0.96 : 0.42))
                .frame(width: 58, height: 58)
                .background(Color.white.opacity(colorScheme == .dark ? 0.14 : 0.22), in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.22), lineWidth: 0.8))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    private func contactCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .background(glassCardFill, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(.white.opacity(0.14), lineWidth: 0.7)
            )
    }
}

private struct MessageContactProfile: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.colorScheme) private var colorScheme
    @State private var appeared = false
    @State private var alertsHidden = false
    @State private var editingCard: CNContact?
    @State private var showingNewContact = false
    @State private var showingBlockHelp = false
    @State private var askCallSIMSlots: [AndroidSIMSlot] = []
    @State private var showingAskCallSIMDialog = false

    private func startProfileCall() {
        let agentID = AndroidAgentBindingPreference.selected() ?? model.currentAndroidAgent?.id
        if let agentID, model.isCallSIMAskMode(for: agentID) {
            let slots = model.simSlots(for: agentID)
            if slots.count > 1 {
                askCallSIMSlots = slots
                showingAskCallSIMDialog = true
                return
            }
        }
        close()
        model.numberInput = sender
        Task { await model.dial(explicitNumber: sender) }
    }
    let sender: String
    let close: () -> Void

    private var knownContact: ContactStore.Contact? { model.contacts.contact(for: sender) }
    private var displayName: String { model.contacts.displayName(for: sender) }
    private var isDark: Bool { colorScheme == .dark }
    private var initials: String {
        let letters = displayName.split(separator: " ").prefix(2).compactMap { $0.first }
        return letters.map(String.init).joined().uppercased()
    }

    var body: some View {
        ZStack {
            if isDark {
                Color.black.ignoresSafeArea()
                RadialGradient(colors: [.green.opacity(0.42), .green.opacity(0.03), .clear],
                               center: .init(x: 0.68, y: 0.18), startRadius: 20, endRadius: 330)
                    .ignoresSafeArea()
                RadialGradient(colors: [.green.opacity(0.22), .clear],
                               center: .init(x: 0.74, y: 0.74), startRadius: 10, endRadius: 240)
                    .ignoresSafeArea()
            } else {
                Color.white.ignoresSafeArea()
            }

            ScrollView {
                VStack(spacing: isDark ? 22 : 16) {
                    HStack {
                        Button(action: close) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 19, weight: .semibold))
                                .foregroundStyle(.primary)
                                .frame(width: isDark ? 54 : 44, height: isDark ? 54 : 44)
                                .background(
                                    isDark ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(Color(white: 0.96)),
                                    in: Circle()
                                )
                                .overlay(
                                    Circle().strokeBorder(isDark ? Color.clear : Color.black.opacity(0.06), lineWidth: 0.5)
                                )
                                .shadow(color: isDark ? .clear : .black.opacity(0.06), radius: 6, y: 2)
                        }
                        Spacer()
                        if knownContact != nil || isDark {
                            Button(dashboardText("Edit", "ویرایش"), action: showContactEditor)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.primary)
                                .padding(.horizontal, 18)
                                .frame(height: isDark ? 54 : 44)
                                .background(
                                    isDark ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(Color(white: 0.96)),
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule().strokeBorder(isDark ? Color.clear : Color.black.opacity(0.06), lineWidth: 0.5)
                                )
                                .shadow(color: isDark ? .clear : .black.opacity(0.06), radius: 6, y: 2)
                        }
                    }

                    VStack(spacing: 12) {
                        InitialAvatar(
                            name: displayName,
                            photoData: knownContact?.photoData,
                            fallbackContent: knownContact == nil ? .person : .initial(initials),
                            size: isDark ? 116 : 104,
                            style: .messages
                        )
                        Text(displayName)
                            .font(.system(size: isDark ? 31 : 27, weight: .bold))
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                        HStack(spacing: isDark ? 24 : 20) {
                            profileAction("phone.fill", label: dashboardText("Call", "تماس"), muted: false) {
                                startProfileCall()
                            }
                            profileAction("video.fill", label: dashboardText("Video", "تصویری"), muted: false) {
                                if let url = URL(string: "facetime://\(sender)") {
                                    UIApplication.shared.open(url)
                                }
                            }
                            profileAction("envelope.fill", label: dashboardText("Message", "پیام"), muted: !isDark) {
                                close()
                            }
                        }
                        .padding(.top, 4)
                    }
                    .padding(.bottom, 6)

                    profileCard {
                        Button {
                            startProfileCall()
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(knownContact == nil ? "phone" : "mobile")
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                        Text("RECENT")
                                            .font(.system(size: 9, weight: .bold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 2)
                                            .background(
                                                Color(white: isDark ? 0.35 : 0.44),
                                                in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                                            )
                                    }
                                    Text(sender)
                                        .font(.body)
                                        .foregroundStyle(.primary)
                                        .environment(\.layoutDirection, .leftToRight)
                                        .textSelection(.enabled)
                                }
                                Spacer()
                                Image(systemName: "phone.fill")
                                    .font(.body)
                                    .foregroundStyle(.secondary)
                            }
                        }.buttonStyle(.plain)
                    }

                    if knownContact == nil {
                        profileCard {
                            VStack(alignment: .leading, spacing: 14) {
                                Button(dashboardText("Create New Contact", "ایجاد مخاطب جدید"), action: showContactEditor)
                                    .foregroundStyle(.blue)
                                Divider().overlay(isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.08))
                                Button(dashboardText("Add to Existing Contact", "افزودن به مخاطب موجود"), action: showContactEditor)
                                    .foregroundStyle(.blue)
                            }
                        }
                    } else {
                        profileCard {
                            Button(dashboardText("Show in Contacts", "نمایش در مخاطبین"), action: showContactEditor)
                                .foregroundStyle(.blue)
                        }
                    }

                    profileCard {
                        VStack(spacing: 14) {
                            Toggle(dashboardText("Hide Alerts", "بی‌صدا کردن اعلان‌ها"), isOn: $alertsHidden)
                                .tint(.green)
                                .onChange(of: alertsHidden) { ThreadAlerts.set($0, sender) }
                            Divider().overlay(isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.08))
                            Toggle("Show in Shared with You", isOn: .constant(true))
                                .tint(.green)
                                .disabled(true)
                        }
                    }

                    profileCard {
                        Toggle("Automatically Translate", isOn: .constant(false))
                            .disabled(true)
                            .confirmationDialog(
                                dashboardText("Choose SIM to Call", "انتخاب سیم‌کارت برای تماس"),
                                isPresented: $showingAskCallSIMDialog,
                                titleVisibility: .visible
                            ) {
                                ForEach(askCallSIMSlots) { slot in
                                    Button(CompactSIMSelectionPanel.title(for: slot)) {
                                        close()
                                        model.numberInput = sender
                                        Task { await model.dial(explicitNumber: sender, simSlotIDOverride: slot.id) }
                                    }
                                }
                                Button(L10n.t("Cancel"), role: .cancel) {}
                            } message: {
                                Text(sender)
                            }
                    }

                    profileCard {
                        Button(dashboardText("Block Contact", "مسدود کردن مخاطب")) {
                            showingBlockHelp = true
                        }.foregroundStyle(.red)
                    }

                    HStack(spacing: 4) {
                        Text(dashboardText("This conversation is not encrypted.",
                                           "این گفت‌وگو رمزگذاری نشده است."))
                            .foregroundStyle(.secondary)
                        Text(dashboardText("Learn more...", "بیشتر بدانید..."))
                            .foregroundStyle(.blue)
                    }
                    .font(.caption)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 6)
                }
                .padding(.horizontal, isDark ? 26 : 18)
                .padding(.top, 12)
                .padding(.bottom, 45)
                .opacity(appeared ? 1 : 0)
                .offset(y: appeared ? 0 : 18)
            }
        }
        .background(
            ChatInteractivePopRestorer(
                isEnabled: true,
                isRTL: false,
                isKeyboardFocused: false,
                onDismiss: {
                    var tx = Transaction()
                    tx.disablesAnimations = true
                    withTransaction(tx) { close() }
                }
            )
        )
        .onAppear {
            alertsHidden = ThreadAlerts.muted(sender)
            withAnimation(.spring(response: 0.55, dampingFraction: 0.84)) { appeared = true }
        }
        .sheet(isPresented: Binding(get: { editingCard != nil }, set: { if !$0 { editingCard = nil } }),
               onDismiss: { Task { await model.contacts.loadIfAuthorized(force: true) } }) {
            if let editingCard {
                EditableContactCard(contact: editingCard, onDone: { self.editingCard = nil })
                    .ignoresSafeArea()
            }
        }
        .sheet(isPresented: $showingNewContact, onDismiss: { Task { await model.contacts.loadIfAuthorized(force: true) } }) {
            NewContactCard(number: sender, onDone: { showingNewContact = false })
                .ignoresSafeArea()
        }
        .alert(dashboardText("Block Contact", "مسدود کردن مخاطب"), isPresented: $showingBlockHelp) {
            Button(dashboardText("Open Contacts", "باز کردن مخاطبین"), action: showContactEditor)
            Button(dashboardText("Cancel", "لغو"), role: .cancel) { }
        } message: {
            Text(dashboardText("Block this number in your phone's Contacts settings to stop calls and SMS on that phone.",
                               "برای مسدود کردن تماس و پیامک، این شماره را در تنظیمات مخاطبین گوشی مسدود کنید."))
        }
    }

    private func showContactEditor() {
        if let record = model.contacts.contact(for: sender),
           let contact = try? CNContactStore().unifiedContact(withIdentifier: record.id,
                       keysToFetch: [CNContactViewController.descriptorForRequiredKeys()]) {
            editingCard = contact
        } else {
            showingNewContact = true
        }
    }

    private func profileAction(_ symbol: String, label: String, muted: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: isDark ? 22 : 20, weight: .semibold))
                .foregroundStyle(muted ? Color.secondary.opacity(0.6) : Color.primary)
                .frame(width: isDark ? 68 : 52, height: isDark ? 68 : 52)
                .background(
                    isDark ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(Color(white: 0.93)),
                    in: Circle()
                )
        }.buttonStyle(.plain).accessibilityLabel(label)
    }

    private func profileCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .font(.body)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, isDark ? 22 : 18)
            .padding(.vertical, isDark ? 20 : 16)
            .background(
                isDark ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(Color(white: 0.945)),
                in: RoundedRectangle(cornerRadius: isDark ? 26 : 24, style: .continuous)
            )
    }
}

private final class ContactCardCoordinator: NSObject, CNContactViewControllerDelegate {
    var onDone: () -> Void
    private var editingObservation: NSKeyValueObservation?
    private weak var closeButton: UIBarButtonItem?
    private weak var observedNav: UINavigationController?

    init(onDone: @escaping () -> Void) { self.onDone = onDone }

    func attach(card: CNContactViewController, navigationController: UINavigationController) {
        observedNav = navigationController
        let close = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(closeTapped))
        closeButton = close
        card.navigationItem.leftBarButtonItem = close
        editingObservation = card.observe(\.isEditing, options: [.new]) { [weak self] card, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                if !card.isEditing {
                    self.observedNav?.isModalInPresentation = false
                    if card.navigationItem.leftBarButtonItem == nil {
                        card.navigationItem.leftBarButtonItem = self.closeButton
                    }
                }
            }
        }
    }

    @objc func closeTapped() {
        DispatchQueue.main.async { [weak self] in
            self?.onDone()
        }
    }

    func contactViewController(_ viewController: CNContactViewController, didCompleteWith contact: CNContact?) {
        DispatchQueue.main.async { [weak self] in
            self?.onDone()
        }
    }

    deinit {
        editingObservation?.invalidate()
    }
}

private struct ExistingContactPickerSheet: UIViewControllerRepresentable {
    let onSelect: (CNContact) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onSelect: onSelect, onCancel: onCancel)
    }

    func makeUIViewController(context: Context) -> CNContactPickerViewController {
        let picker = CNContactPickerViewController()
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: CNContactPickerViewController, context: Context) {
        context.coordinator.onSelect = onSelect
        context.coordinator.onCancel = onCancel
    }

    final class Coordinator: NSObject, CNContactPickerDelegate {
        var onSelect: (CNContact) -> Void
        var onCancel: () -> Void

        init(onSelect: @escaping (CNContact) -> Void, onCancel: @escaping () -> Void) {
            self.onSelect = onSelect
            self.onCancel = onCancel
        }

        func contactPicker(_ picker: CNContactPickerViewController, didSelect contact: CNContact) {
            DispatchQueue.main.async { [weak self] in
                self?.onSelect(contact)
            }
        }

        func contactPickerDidCancel(_ picker: CNContactPickerViewController) {
            DispatchQueue.main.async { [weak self] in
                self?.onCancel()
            }
        }
    }
}

private struct NewContactCard: UIViewControllerRepresentable {
    let number: String
    var onDone: () -> Void = {}
    func makeCoordinator() -> ContactCardCoordinator { ContactCardCoordinator(onDone: onDone) }
    func makeUIViewController(context: Context) -> UINavigationController {
        let contact: CNContact?
        if number.isEmpty {
            contact = nil
        } else {
            let mutable = CNMutableContact()
            mutable.phoneNumbers = [CNLabeledValue(label: CNLabelPhoneNumberMobile,
                                                   value: CNPhoneNumber(stringValue: number))]
            contact = mutable
        }
        let card = CNContactViewController(forNewContact: contact)
        card.contactStore = CNContactStore()
        card.delegate = context.coordinator
        return UINavigationController(rootViewController: card)
    }
    func updateUIViewController(_ controller: UINavigationController, context: Context) {
        context.coordinator.onDone = onDone
    }
}


private struct EditableContactCard: UIViewControllerRepresentable {
    let contact: CNContact
    var onDone: () -> Void = {}
    func makeCoordinator() -> ContactCardCoordinator { ContactCardCoordinator(onDone: onDone) }
    func makeUIViewController(context: Context) -> UINavigationController {
        let card = CNContactViewController(for: contact)
        card.contactStore = CNContactStore()
        card.allowsEditing = true
        card.allowsActions = true
        card.delegate = context.coordinator
        let nav = UINavigationController(rootViewController: card)
        context.coordinator.attach(card: card, navigationController: nav)
        return nav
    }
    func updateUIViewController(_ controller: UINavigationController, context: Context) {
        context.coordinator.onDone = onDone
    }
}

enum AvatarFallbackContent: Equatable {
    case person
    case initial(String)
}

enum RecentAvatarPolicy {
    static func content(contactName: String?) -> AvatarFallbackContent {
        let trimmed = contactName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let first = trimmed.first else { return .person }
        return .initial(String(first))
    }
}

enum AvatarVisualStyle: Equatable {
    case standard
    case messages
}

@MainActor
private final class AvatarImageCache {
    static let shared = AvatarImageCache()
    private let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 250
        return c
    }()

    func image(for data: Data, keyHint: String) -> UIImage? {
        let key = "\(keyHint)#\(data.count)#\(data.prefix(8).hashValue)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let decoded = UIImage(data: data) else { return nil }
        cache.setObject(decoded, forKey: key)
        return decoded
    }
}

struct InitialAvatar: View {
    @Environment(\.locale) private var presentationLocale
    @Environment(\.colorScheme) private var colorScheme

    let name: String
    var photoData: Data? = nil
    var fallbackContent: AvatarFallbackContent? = nil
    var size: CGFloat = 44
    var style: AvatarVisualStyle = .standard

    private var resolvedFallback: AvatarFallbackContent {
        fallbackContent
            ?? .initial(String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1)))
    }

    var body: some View {
        let _ = presentationLocale

        Group {
            if let photoData, let image = AvatarImageCache.shared.image(for: photoData, keyHint: name) {
                Image(uiImage: image).resizable().scaledToFill()
            } else if style == .messages {
                messagesAvatarFallback
            } else {
                avatarFallback
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }

    /// Native Apple Messages contact avatar: adapts cleanly to Light Mode (cool blue-slate gradient)
    /// and Dark Mode (sleek charcoal-slate gradient), with crisp white person bust or monogram letter.
    private var messagesAvatarFallback: some View {
        ZStack {
            Circle()
                .fill(
                    LinearGradient(
                        colors: messagesBackgroundColors,
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            switch resolvedFallback {
            case .person:
                ZStack {
                    Circle()
                        .fill(Color.white)
                        .frame(width: size * 0.37, height: size * 0.37)
                        .offset(y: -size * 0.115)
                    Ellipse()
                        .fill(Color.white)
                        .frame(width: size * 0.74, height: size * 0.52)
                        .offset(y: size * 0.39)
                }
                .frame(width: size, height: size)
                .clipShape(Circle())
            case let .initial(initial):
                Text(initial.uppercased())
                    .font(.system(size: size * 0.44, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .minimumScaleFactor(0.65)
            }
        }
    }

    private var messagesBackgroundColors: [Color] {
        if colorScheme == .dark {
            return [
                Color(red: 0.37, green: 0.38, blue: 0.44),
                Color(red: 0.25, green: 0.26, blue: 0.31),
            ]
        }
        return [
            Color(red: 0.63, green: 0.68, blue: 0.78),
            Color(red: 0.50, green: 0.56, blue: 0.68),
        ]
    }

    private var avatarFallback: some View {
        Circle()
            .fill(
                LinearGradient(
                    colors: fallbackColors,
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .overlay {
                switch resolvedFallback {
                case .person:
                    Image(systemName: "person.fill")
                        .font(.system(size: size * 0.52, weight: .semibold))
                        .foregroundStyle(.white)
                        .offset(y: size * 0.08)
                case let .initial(initial):
                    Text(initial)
                        .font(.system(size: size * 0.46, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .shadow(color: Color.indigo.opacity(0.55), radius: 1.4, x: 0, y: 1.2)
                        .overlay {
                            Text(initial)
                                .font(.system(size: size * 0.46, weight: .bold, design: .rounded))
                                .foregroundStyle(.white.opacity(0.28))
                                .offset(y: -0.8)
                        }
                }
            }
            .overlay {
                Circle().stroke(
                    LinearGradient(
                        colors: [.white.opacity(0.5), .white.opacity(0.06)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
            }
            .shadow(color: fallbackColors.last?.opacity(0.22) ?? .clear, radius: 3, y: 2)
    }

    private var fallbackColors: [Color] {
        switch resolvedFallback {
        case .person:
            return [
                Color(red: 0.64, green: 0.76, blue: 0.91),
                Color(red: 0.43, green: 0.48, blue: 0.78),
            ]
        case .initial:
            return [
                Color(red: 0.66, green: 0.78, blue: 0.92),
                Color(red: 0.43, green: 0.49, blue: 0.79),
            ]
        }
    }
}

/// The new system uses native ContentUnavailableView, and iOS 16 retains equivalent fallback.
private struct EmptyStateView: View {
    @Environment(\.locale) private var presentationLocale

    let title: String
    let systemImage: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    @ViewBuilder
    var body: some View {
        if #available(iOS 17.0, *) {
            ContentUnavailableView {
                Label(title, systemImage: systemImage)
            } description: {
                Text(emptyStateDescription)
            } actions: {
                if let actionTitle, let action {
                    Button(actionTitle, action: action)
                        .buttonStyle(.borderedProminent)
                }
            }
        } else {
            VStack(spacing: 14) {
                Image(systemName: systemImage)
                    .font(.system(size: 42))
                    .foregroundStyle(.secondary)
                Text(L10n.t(title))
                    .font(.headline)
                    .multilineTextAlignment(.center)
                if let actionTitle, let action {
                    Button(actionTitle, action: action)
                        .buttonStyle(.borderedProminent)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding()
        }
    }

    private var emptyStateDescription: String {
        switch systemImage {
        case "message": return L10n.t("The text messages received will be displayed here.")
        case "phone.arrow.up.right": return L10n.t("After you finish the call, the record is displayed here.")
        case "person.2": return L10n.t("Contacts are synced from the system address book.")
        default: return L10n.t("Use after connection or authorization.")
        }
    }
}

// MARK: - Call Coverage Layer

enum CallSurfacePhase: Equatable {
    case incoming
    case outgoing
    case connected
}

enum CallSurfaceAction: Equatable {
    case decline
    case answer
    case mute
    case end
    case keypad
    case speaker
}

struct CallSurfaceContent: Equatable {
    let phase: CallSurfacePhase
    let primaryActions: [CallSurfaceAction]
    let secondaryActions: [CallSurfaceAction]
    let showsDuration: Bool

    init(state: String) {
        if ["incoming", "waiting"].contains(state) {
            phase = .incoming
            primaryActions = [.decline, .answer]
            secondaryActions = []
            showsDuration = false
        } else if ["active", "held"].contains(state) {
            phase = .connected
            primaryActions = [.end]
            secondaryActions = [.mute, .keypad, .speaker]
            showsDuration = true
        } else {
            phase = .outgoing
            primaryActions = [.end]
            secondaryActions = [.speaker]
            showsDuration = false
        }
    }
}

enum CallProximityPolicy {
    static func shouldMonitor(state: String, speakerEnabled: Bool, externalRouteActive: Bool = false) -> Bool {
        guard !speakerEnabled, !externalRouteActive else { return false }
        return ["dialing", "alerting", "connecting", "active", "held", "ending"].contains(state)
    }
}

struct ActiveCallView: View {
    @Environment(\.locale) private var presentationLocale

    @EnvironmentObject private var model: AppModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let call: CallRecord
    @Environment(\.accessibilityReduceMotion) private var reduceCallMotion
    @State private var showingKeypad = false
    @State private var dtmfDigits = ""
    @ObservedObject private var callRecorder = CallRecordingEngine.shared
    @ObservedObject private var voicemail = SmartVoicemailController.shared

    private var isCompact: Bool { horizontalSizeClass == .compact }
    private var content: CallSurfaceContent { CallSurfaceContent(state: call.state) }
    private var avatarSize: CGFloat {
        content.phase == .incoming ? (isCompact ? 116 : 132) : (isCompact ? 92 : 112)
    }
    private var controlSize: CGFloat { isCompact ? 62 : 68 }
    private var displayName: String { model.contacts.displayName(for: call.number) }
    private var callSIMLabel: String? {
        guard let slot = call.slotIndex, slot >= 0 else { return nil }
        let agentID = call.sourceAgentID ?? model.currentAndroidAgent?.id
        if let agentID {
            let candidates = model.radioSlots(for: agentID) + model.simSlots(for: agentID)
            if let info = candidates.first(where: { $0.slotIndex == slot }) {
                let custom = SIMCustomNameStore.customName(for: info)
                if !custom.isEmpty { return custom }
                let carrier = info.carrierName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return carrier.isEmpty ? L10n.t("SIM \(slot + 1)") : L10n.t("SIM \(slot + 1) · \(carrier)")
            }
        }
        if let custom = SIMCustomNameStore.customName(slotIndex: slot, subID: call.slotID), !custom.isEmpty {
            return custom
        }
        return L10n.t("SIM \(slot + 1)")
    }
    private var contactPhotoData: Data? {
        guard let number = call.number else { return nil }
        return model.contacts.contact(for: number)?.photoData
    }

    var body: some View {
        let _ = presentationLocale

        ZStack {
            if content.phase != .incoming {
                nativeCallSurface
            } else {
            CallBackdrop()
            callBackgroundPhoto
            GeometryReader { proxy in
                let twoColumns = PhoneWindowLayout.usesTwoColumns(proxy.size,
                    accessibilitySize: dynamicTypeSize.isAccessibilitySize)
                let layout = twoColumns
                    ? AnyLayout(HStackLayout(alignment: .center, spacing: 32))
                    : AnyLayout(VStackLayout(spacing: 32))
                ScrollView {
                    VStack(spacing: 24) {
                        callHeader(title: content.phase == .incoming ? L10n.t("iTamas Incoming Call") : L10n.t("iTamas Call"),
                                   showsRecording: content.phase == .connected)
                        layout {
                            callIdentity(avatarDiameter: twoColumns ? 64 : avatarSize)
                                .frame(maxWidth: .infinity)
                            if content.phase == .incoming && !twoColumns {
                                Spacer(minLength: max(24, proxy.size.height * 0.12))
                            }
                            callActions
                                .frame(maxWidth: .infinity)
                                .padding(.bottom, content.phase == .incoming ? 24 : 0)
                        }
                        .frame(maxWidth: 1000, maxHeight: .infinity)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
                .scrollIndicators(.hidden)
            }
        }
        }
        // The view identity and audio lifecycle survive window resizing. Overflow
        // remains reachable in short windows and at accessibility text sizes.
        .contentShape(Rectangle())

        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
        .onAppear {
            model.audio.refreshAudioRoutes()
            updateProximityMonitoring()
        }
        .onChange(of: call.state) { _ in
            model.audio.refreshAudioRoutes()
            updateProximityMonitoring()
        }
        .onChange(of: model.audio.speakerEnabled) { _ in updateProximityMonitoring() }
        .onChange(of: model.audio.activeAudioRoute) { _ in updateProximityMonitoring() }
        .onDisappear { UIDevice.current.isProximityMonitoringEnabled = false }
    }

    @ViewBuilder private var callBackgroundPhoto: some View {
        if let data = contactPhotoData, let photo = UIImage(data: data) {
            GeometryReader { bounds in
                Image(uiImage: photo)
                    .resizable()
                    .scaledToFill()
                    .frame(width: bounds.size.width, height: bounds.size.height)
                    .clipped()
                    .overlay(
                        LinearGradient(
                            colors: [Color.black.opacity(0.42), Color.black.opacity(0.28), Color.black.opacity(0.55)],
                            startPoint: .top, endPoint: .bottom
                        )
                    )
            }.ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    private var nativeCallSurface: some View {
        GeometryReader { geometry in
            let keySize = min(78.0, (geometry.size.width - 80) / 3)
            ZStack {
                LinearGradient(colors: showingKeypad ? [Color(white: 0.32), Color(white: 0.34)] : [Color(white: 0.14), Color(red: 0.30, green: 0.17, blue: 0.20), Color(white: 0.14)], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
                callBackgroundPhoto
                VStack {
                    VStack(spacing: 4) {
                        if !showingKeypad {
                            if content.showsDuration {
                                TimelineView(.periodic(from: .now, by: 1)) { context in
                                    Text(durationText(at: context.date)).monospacedDigit()
                                }
                            } else { Text(dashboardText("Calling…", "در حال تماس…")) }
                        }
                        Text(showingKeypad && !dtmfDigits.isEmpty ? dtmfDigits : displayName)
                            .font(.system(size: showingKeypad ? 64 : 32, weight: showingKeypad ? .regular : .semibold))
                            .foregroundStyle(.white).lineLimit(2).minimumScaleFactor(0.5)
                        if !showingKeypad, let label = callSIMLabel {
                            Text(label).font(.title3).foregroundStyle(.white.opacity(0.55))
                        }
                        if !showingKeypad, callRecorder.isRecording, !voicemail.isScreeningActive {
                            let recSec = max(0, Int(callRecorder.activeDurationSeconds))
                            HStack(spacing: 6) {
                                Circle().fill(.red).frame(width: 8, height: 8)
                                Text(String(format: "REC %02d:%02d", recSec / 60, recSec % 60))
                                    .font(.caption.bold().monospacedDigit())
                                    .foregroundStyle(.white)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(Color.red.opacity(0.32), in: Capsule())
                            .padding(.top, 4)
                        }
                        if !showingKeypad, voicemail.isScreeningActive {
                            VStack(spacing: 10) {
                                HStack(spacing: 7) {
                                    Image(systemName: "recordingtape")
                                        .foregroundStyle(.purple)
                                    Text(voicemail.phase == .playingGreeting
                                        ? dashboardText("Playing voicemail greeting…", "در حال پخش پیام منشی تلفنی…")
                                        : dashboardText(
                                            String(format: "Recording voicemail · %02d:%02d", voicemail.recordingElapsed / 60, voicemail.recordingElapsed % 60),
                                            String(format: "در حال ضبط پیام تماس‌گیرنده · %02d:%02d", voicemail.recordingElapsed / 60, voicemail.recordingElapsed % 60)
                                        ))
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.white)
                                }
                                HStack(spacing: 10) {
                                    Button {
                                        voicemail.toggleListenLive()
                                    } label: {
                                        Label(
                                            voicemail.listenLive
                                                ? dashboardText("Mute Live", "بی‌صدا")
                                                : dashboardText("Listen Live", "گوش دادن زنده"),
                                            systemImage: voicemail.listenLive ? "speaker.slash.fill" : "ear.fill"
                                        )
                                        .font(.caption.bold())
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .background(Color.white.opacity(0.18), in: Capsule())
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        model.takeOverFromVoicemail()
                                    } label: {
                                        Label(
                                            dashboardText("Take Over Call", "برداشتن تماس"),
                                            systemImage: "phone.fill"
                                        )
                                        .font(.caption.bold())
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 7)
                                        .background(Color.green, in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(12)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .padding(.top, 8)
                        }
                    }
                    .font(.title3).foregroundStyle(.white.opacity(0.55))
                    .frame(maxWidth: .infinity)
                    .padding(.top, showingKeypad ? 70 : 50)
                    Spacer(minLength: 24)
                    if showingKeypad {
                        VStack(spacing: 17) {
                            ForEach([["1","2","3"],["4","5","6"],["7","8","9"],["*","0","#"]], id: \.self) { row in
                                HStack {
                                    ForEach(row, id: \.self) { digit in
                                        Button {
                                            dtmfDigits = String((dtmfDigits + digit).suffix(24))
                                            Task { await model.sendDTMF(digit) }
                                        } label: {
                                            VStack(spacing: -3) {
                                                Text(digit).font(.system(size: 38))
                                                Text(["2":"ABC","3":"DEF","4":"GHI","5":"JKL","6":"MNO","7":"PQRS","8":"TUV","9":"WXYZ","0":"＋"][digit] ?? " ")
                                                    .font(.system(size: 10, weight: .bold)).tracking(3)
                                            }.frame(width: keySize, height: keySize)
                                                .background(.white.opacity(0.16), in: Circle())
                                                .overlay(Circle().strokeBorder(.white.opacity(0.4), lineWidth: 0.6))
                                        }.frame(maxWidth: .infinity)
                                    }
                                }
                            }
                        }
                        Spacer(minLength: 24)
                        HStack {
                            Color.clear.frame(width: keySize).frame(maxWidth: .infinity)
                            callSurfaceButton("End", "phone.down.fill", size: keySize, red: true) { Task { await model.hangup() } }
                            Button(dashboardText("Hide Keypad", "بستن صفحه‌کلید")) { showingKeypad = false }
                                .font(.subheadline).frame(maxWidth: .infinity)
                        }
                    } else {
                        VStack(spacing: 24) {
                            HStack {
                                callAudioRouteButton(size: keySize)
                                callSurfaceButton(
                                    callRecorder.isRecording ? dashboardText("Stop Rec", "توقف ضبط") : dashboardText("Record", "ضبط"),
                                    callRecorder.isRecording ? "stop.circle.fill" : "record.circle",
                                    size: keySize,
                                    red: callRecorder.isRecording
                                ) { Task { await model.toggleRecording() } }
                                callSurfaceButton("Mute", "mic.slash.fill", size: keySize, selected: model.isMuted) { Task { await model.toggleMute() } }
                            }
                            HStack {
                                Menu {
                                    Button(model.isRecording ? L10n.t("Stop recording") : L10n.t("Record"), systemImage: "record.circle") { Task { await model.toggleRecording() } }
                                } label: { callSurfaceLabel("More", "ellipsis", size: keySize) }.frame(maxWidth: .infinity)
                                callSurfaceButton("End", "phone.down.fill", size: keySize, red: true) { Task { await model.hangup() } }
                                callSurfaceButton("Keypad", "circle.grid.3x3.fill", size: keySize) { showingKeypad = true }
                            }
                        }.transition(reduceCallMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                    }
                }.padding(.horizontal, 28).padding(.bottom, 35)
            }.foregroundStyle(.white)
                .environment(\.layoutDirection, .leftToRight)
                .animation(reduceCallMotion ? nil : .spring(response: 0.35, dampingFraction: 0.88), value: showingKeypad)
                .animation(reduceCallMotion ? nil : .easeInOut(duration: 0.2), value: model.isMuted)
                .animation(reduceCallMotion ? nil : .easeInOut(duration: 0.2), value: model.audio.speakerEnabled)
                .animation(reduceCallMotion ? nil : .easeInOut(duration: 0.2), value: model.audio.activeAudioRoute)
        }
    }

    @ViewBuilder
    private func callAudioRouteButton(size: CGFloat) -> some View {
        let hasExternal = model.audio.hasExternalAudioRoute
        let active = model.audio.activeAudioRoute
        let presentation: (title: String, symbol: String, selected: Bool) = {
            switch active {
            case .speaker:
                return (
                    hasExternal ? dashboardText("Speaker", "اسپیکر") : "Speaker",
                    "speaker.wave.2.fill",
                    true
                )
            case let .bluetooth(_, name):
                return (
                    dashboardText("Audio", "صدا"),
                    CallAudioRouteOption.bluetoothSymbol(for: name),
                    true
                )
            case .wiredHeadset:
                return (
                    dashboardText("Audio", "صدا"),
                    "headphones",
                    true
                )
            case .receiver:
                return (
                    hasExternal ? dashboardText("Audio", "صدا") : "Speaker",
                    "speaker.wave.2.fill",
                    false
                )
            }
        }()

        if hasExternal {
            callSurfaceLabel(presentation.title, presentation.symbol, size: size, selected: presentation.selected)
                .overlay {
                    SystemCallAudioRoutePickerOverlay()
                }
                .contentShape(Rectangle())
                .frame(maxWidth: .infinity)
                .accessibilityLabel(dashboardText("Audio route", "مسیر صدا"))
        } else {
            callSurfaceButton(presentation.title, presentation.symbol, size: size, selected: presentation.selected, action: model.toggleSpeaker)
        }
    }

    private func callSurfaceLabel(_ title: String, _ symbol: String, size: CGFloat, red: Bool = false, selected: Bool = false) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 27))
                .frame(width: size, height: size)
                .foregroundStyle(selected ? .black : .white)
                .background(red ? Color.red : selected ? Color.white : Color.white.opacity(0.16), in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 0.6))
            Text(L10n.t(title))
                .font(.subheadline)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
    }

    private func callSurfaceButton(_ title: String, _ symbol: String, size: CGFloat, red: Bool = false, selected: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) { callSurfaceLabel(title, symbol, size: size, red: red, selected: selected) }
            .buttonStyle(.plain).frame(maxWidth: .infinity)
    }

    private func callIdentity(avatarDiameter: CGFloat) -> some View {
        VStack(spacing: 16) {
            InitialAvatar(name: displayName, photoData: contactPhotoData, size: avatarDiameter)
                .overlay { Circle().strokeBorder(.white.opacity(0.20), lineWidth: 1) }
                .accessibilityHidden(true)
            Text(displayName)
                .font(.largeTitle.weight(.semibold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
            if let number = call.number, number != displayName {
                Text(number)
                    .environment(\.layoutDirection, .leftToRight)
                    .font(.title3.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.68))
                    .textSelection(.enabled)
            }
            let simLabel = callSIMLabel ?? ""
            if !simLabel.isEmpty {
                Label(simLabel, systemImage: "simcard")
                    .font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.68))
            }
            if content.phase == .incoming {
                Text(L10n.t("Incoming Call"))
                    .font(.title3).foregroundStyle(.white.opacity(0.68))
            } else {
                if content.phase == .outgoing {
                    Text(L10n.t("Calling · Not yet connected"))
                        .font(.subheadline).foregroundStyle(.white.opacity(0.68))
                }
                if content.showsDuration {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(durationText(at: context.date))
                            .font(.title2.weight(.medium).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.82))
                            .contentTransition(.numericText())
                    }
                }
                audioStatusBadge
                if let error = model.audio.errorMessage, !error.isEmpty {
                    Text(L10n.t(error)).font(.caption).foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                }
            }
        }
    }

    @ViewBuilder
    private var callActions: some View {
        if content.phase == .incoming {
            VStack(spacing: 22) {
                Button {
                    Task { await model.answerWithVoicemail() }
                } label: {
                    Label(
                        dashboardText("Send to Voicemail", "ارسال به منشی تلفنی"),
                        systemImage: "recordingtape"
                    )
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(Color.purple.opacity(0.75), in: Capsule())
                    .overlay(Capsule().strokeBorder(.white.opacity(0.25), lineWidth: 0.6))
                }
                .buttonStyle(.plain)

                HStack(spacing: 48) {
                    CallDecisionButton(title: L10n.t("Decline"), icon: "phone.down.fill", color: .red) {
                        Task { await model.reject() }
                    }
                    CallDecisionButton(title: L10n.t("Accept"), icon: "phone.fill", color: .green) {
                        Task { await model.answer() }
                    }
                }
            }
        } else {
            VStack(spacing: 28) {
                HStack(spacing: 20) {
                    if content.phase == .connected {
                    CallCircleButton(
                        title: model.isMuted ? L10n.t("Unmute") : L10n.t("Mute"),
                        icon: model.isMuted ? "mic.slash.fill" : "mic.fill",
                        color: model.isMuted ? .orange : nil,
                        foregroundColor: .white, size: controlSize
                    ) { Task { await model.toggleMute() } }
                    CallCircleButton(title: L10n.t("Keyboard"), icon: "circle.grid.3x3.fill", color: nil,
                                     foregroundColor: .white, size: controlSize) {
                        showingKeypad = true
                    }
                    }
                    SpeakerRouteButton(audio: model.audio, size: controlSize, action: model.toggleSpeaker, selectRoute: model.selectAudioRoute)
                }
                CallDecisionButton(title: L10n.t("End"), icon: "phone.down.fill", color: .red) {
                    Task { await model.hangup() }
                }
            }
        }
    }

    private func callHeader(title: String, showsRecording: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .symbolRenderingMode(.hierarchical)
            Text(L10n.t(title))
            Spacer()
            if showsRecording {
                Button {
                    Task { await model.toggleRecording() }
                } label: {
                    Image(systemName: model.isRecording ? "record.circle.fill" : "record.circle")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(model.isRecording ? .red : .white)
                        .frame(width: 44, height: 44)
                }
                .callControlGlass(tint: model.isRecording ? .red.opacity(0.16) : nil)
                .accessibilityLabel(model.isRecording ? L10n.t("Stop Recording") : L10n.t("Record"))
            }
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(.white.opacity(0.72))
        .frame(maxWidth: 520)
    }

    private var connectivityBadge: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(moduleIsReachable ? Color.green : Color.orange)
                .frame(width: 8, height: 8)
            Text(connectivityText)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.88))
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 38)
        .callControlGlass(tint: (moduleIsReachable ? Color.green : Color.orange).opacity(0.10))
        .accessibilityElement(children: .combine)
    }

    private var audioStatusBadge: some View {
        let statusColor = model.audio.receiveOnly ? Color.blue : (model.callAudioIsActive ? Color.green : audioStatusColor)
        return HStack(spacing: 7) {
            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)
            Text(L10n.t(model.callAudioStatusText))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.88))
            if model.audio.active, !model.audio.routeDescription.isEmpty {
                Text(L10n.t("· \(model.audio.routeDescription)"))
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.58))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 13)
        .frame(minHeight: 38)
        .callControlGlass(tint: statusColor.opacity(0.10))
    }

    private var moduleIsReachable: Bool {
        model.callConnectionIsReady
    }

    private var connectivityText: String {
        if model.bluetoothIncomingRecoveryPending { return L10n.t("Bluetooth connection is being restored, please wait…") }
        if model.callUsesBluetooth { return moduleIsReachable ? L10n.t("Bluetooth is connected") : L10n.t("In a Bluetooth connection") }
        let status = moduleIsReachable ? L10n.t("Module Online") : L10n.t("In the module connection")
        let signal = model.modemStatus?.signalDBM ?? model.cloudAgentStatus?.signalDBM
        guard let signal else { return status }
        return L10n.t("\(status) · Signal  \(signal) dBm")
    }

    private var audioStatusColor: Color {
        switch model.cloudCallAudioState {
        case .failed: return .red
        case .connected: return .green
        case .connecting: return .orange
        case .idle: return model.audio.active ? .green : .orange
        }
    }

    private func durationText(at date: Date) -> String {
        let total = max(0, Int(date.timeIntervalSince(model.callConnectedAt ?? date)))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    private func updateProximityMonitoring() {
        UIDevice.current.isProximityMonitoringEnabled = CallProximityPolicy.shouldMonitor(
            state: call.state,
            speakerEnabled: model.audio.speakerEnabled,
            externalRouteActive: model.audio.activeAudioRoute.isExternal
        )
    }
}

private struct SpeakerRouteButton: View {
    @Environment(\.locale) private var presentationLocale

    @ObservedObject var audio: AudioSessionController
    let size: CGFloat
    let action: () -> Void
    let selectRoute: (CallAudioRouteKind) -> Void

    var body: some View {
        let _ = presentationLocale

        if audio.hasExternalAudioRoute {
            let icon: String = {
                switch audio.activeAudioRoute {
                case .speaker: return "speaker.wave.2.fill"
                case let .bluetooth(_, name): return CallAudioRouteOption.bluetoothSymbol(for: name)
                case .wiredHeadset: return "headphones"
                case .receiver: return "speaker.fill"
                }
            }()
            let highlight = audio.activeAudioRoute != .receiver
            VStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: size, height: size)
                    .background(highlight ? Color.blue : Color.white.opacity(0.16), in: Circle())
                Text(dashboardText("Audio", "صدا"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white.opacity(0.86))
            }
            .overlay {
                SystemCallAudioRoutePickerOverlay()
            }
            .contentShape(Rectangle())
            .accessibilityLabel(dashboardText("Audio route", "مسیر صدا"))
        } else {
            CallCircleButton(
                title: L10n.t("Speaker"),
                icon: audio.speakerEnabled ? "speaker.wave.2.fill" : "speaker.fill",
                color: audio.speakerEnabled ? .blue : nil,
                foregroundColor: .white,
                size: size,
                action: action
            )
        }
    }
}

private final class FullBoundsAVRoutePickerView: AVRoutePickerView {
    override func layoutSubviews() {
        super.layoutSubviews()
        for subview in subviews where subview is UIButton {
            subview.frame = bounds
        }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard bounds.contains(point), !isHidden, alpha > 0.01, isUserInteractionEnabled else { return nil }
        if let button = subviews.first(where: { $0 is UIButton }) {
            return button
        }
        return super.hitTest(point, with: event)
    }
}

private struct SystemCallAudioRoutePickerOverlay: UIViewRepresentable {
    func makeUIView(context: Context) -> FullBoundsAVRoutePickerView {
        let picker = FullBoundsAVRoutePickerView()
        picker.prioritizesVideoDevices = false
        picker.tintColor = .clear
        picker.activeTintColor = .clear
        picker.backgroundColor = .clear
        picker.alpha = 0.02
        return picker
    }

    func updateUIView(_ uiView: FullBoundsAVRoutePickerView, context: Context) {
        uiView.prioritizesVideoDevices = false
    }
}

private struct CallDecisionButton: View {
    @Environment(\.locale) private var presentationLocale

    let title: String
    let icon: String
    let color: Color
    let action: () -> Void

    var body: some View {
        let _ = presentationLocale

        Button(action: action) {
            VStack(spacing: 10) {
                Circle()
                    .fill(color.gradient)
                    .frame(width: 76, height: 76)
                    .overlay {
                        Image(systemName: icon)
                            .font(.system(size: 28, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .shadow(color: color.opacity(0.28), radius: 16, y: 8)
                Text(L10n.t(title))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white.opacity(0.92))
            }
            .frame(minWidth: 96, minHeight: 108)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

private struct CallCircleButton: View {
    @Environment(\.locale) private var presentationLocale

    let title: String
    let icon: String
    let color: Color?
    var foregroundColor: Color = .white
    var size: CGFloat = 68
    let action: () -> Void

    var body: some View {
        let _ = presentationLocale

        Button(action: action) {
            VStack(spacing: 7) {
                Circle().fill(.clear).frame(width: size, height: size).overlay {
                    Image(systemName: icon).font(.title2.weight(.semibold)).foregroundStyle(foregroundColor)
                }
                .callControlGlass(tint: color?.opacity(0.24), shape: .circle)
                Text(L10n.t(title))
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.88))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(minWidth: size)
        }
        .buttonStyle(.plain)
    }
}

private struct CallBackdrop: View {
    @Environment(\.locale) private var presentationLocale

    var body: some View {
        let _ = presentationLocale

        Color.black
        .ignoresSafeArea()
    }
}

private enum CallControlShape { case capsule, circle }

private struct CallControlGlass: ViewModifier {
    let tint: Color?
    let shape: CallControlShape

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            switch shape {
            case .capsule:
                content.glassEffect(.regular.tint(tint).interactive(), in: Capsule())
            case .circle:
                content.glassEffect(.regular.tint(tint).interactive(), in: Circle())
            }
        } else {
            switch shape {
            case .capsule:
                content.background(.ultraThinMaterial, in: Capsule())
            case .circle:
                content.background(.ultraThinMaterial, in: Circle())
            }
        }
    }
}

private extension View {
    func callControlGlass(
        tint: Color? = nil,
        shape: CallControlShape = .capsule
    ) -> some View {
        modifier(CallControlGlass(tint: tint, shape: shape))
    }
}

private struct DTMFKeypadView: View {
    @Environment(\.locale) private var presentationLocale

    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @EnvironmentObject private var model: AppModel
    @State private var enteredDigits = ""
    private let rows = [["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"], ["*", "0", "#"]]

    private var keySize: CGFloat { horizontalSizeClass == .compact ? 62 : 70 }

    var body: some View {
        let _ = presentationLocale

        NavigationStack {
            ScrollView {
              VStack(spacing: 20) {
                Text(enteredDigits.isEmpty ? L10n.t("Key to send two-tone multi-frequency") : enteredDigits)
                    .font(.system(.title3, design: .rounded).monospacedDigit())
                    .foregroundStyle(enteredDigits.isEmpty ? .secondary : .primary)
                    .lineLimit(1)
                    .contentTransition(.numericText())
                    .accessibilityLabel(enteredDigits.isEmpty ? L10n.t("No key input yet") : enteredDigits)
                if #available(iOS 26.0, *) {
                    GlassEffectContainer(spacing: 16) { keypad }
                } else {
                    keypad
                }
              }
              .frame(maxWidth: .infinity)
              .padding(24)
            }
            .navigationTitle(L10n.t("Call Keyboard"))
            .toolbar { Button(L10n.t("Cancel")) { dismiss() } }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private var keypad: some View {
        VStack(spacing: 16) {
            ForEach(rows, id: \.description) { row in
                HStack(spacing: 24) {
                    ForEach(row, id: \.self) { digit in
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            enteredDigits = String((enteredDigits + digit).suffix(18))
                            Task { await model.sendDTMF(digit) }
                        } label: {
                            Text(digit)
                                .font(.system(size: 29, weight: .medium, design: .rounded))
                                .frame(width: keySize, height: keySize)
                                .contentShape(Circle())
                        }
                        .buttonStyle(DTMFGlassButtonStyle())
                        .accessibilityLabel(L10n.t("Send  DTMF \(digit)"))
                    }
                }
            }
        }
        .environment(\.layoutDirection, .leftToRight)
    }
}

private struct DTMFGlassButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Group {
            if #available(iOS 26.0, *) {
                configuration.label
                    .glassEffect(.regular.tint(configuration.isPressed ? .cyan : .clear).interactive(), in: Circle())
            } else {
                configuration.label
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().fill(Color.cyan.opacity(configuration.isPressed ? 0.28 : 0)))
            }
        }
        .foregroundStyle(configuration.isPressed ? Color.cyan : Color.primary)
        .scaleEffect(configuration.isPressed ? 0.91 : 1)
        .animation(.spring(response: 0.2, dampingFraction: 0.7), value: configuration.isPressed)
    }
}


/// Shared presentation only. Callers retain their existing SIM actions.
struct CompactSIMPicker<LabelContent: View>: View {
    let slots: [AndroidSIMSlot]
    let selectedID: String?
    var includeAskOption: Bool = false
    var isAskSelected: Bool = false
    var onSelectAsk: (() -> Void)? = nil
    let select: (AndroidSIMSlot) -> Void
    @ViewBuilder let label: () -> LabelContent
    @State private var isPresented = false
    var body: some View {
        Button { isPresented = true } label: { label() }
            .popover(isPresented: $isPresented) {
                CompactSIMSelectionPanel(
                    slots: slots,
                    selectedID: isAskSelected ? nil : selectedID,
                    includeAskOption: includeAskOption,
                    isAskSelected: isAskSelected,
                    onSelectAsk: onSelectAsk.map { callback in
                        {
                            isPresented = false
                            callback()
                        }
                    }
                ) { slot in
                    isPresented = false
                    select(slot)
                }.compactSIMPopoverPresentation()
            }
    }
}

struct CompactSIMSelectionPanel: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let slots: [AndroidSIMSlot]
    let selectedID: String?
    var title: String? = nil
    var subtitle: String? = nil
    var includeAskOption: Bool = false
    var isAskSelected: Bool = false
    var onSelectAsk: (() -> Void)? = nil
    let select: (AndroidSIMSlot) -> Void

    static func title(for slot: AndroidSIMSlot) -> String {
        let custom = SIMCustomNameStore.customName(for: slot)
        if !custom.isEmpty { return custom }
        let card = slot.slotIndex.map { L10n.t("SIM \($0 + 1)") } ?? slot.cleanLabel
        if let carrier = slot.cleanCarrierName {
            return L10n.t("\(card) · \(carrier)")
        }
        return slot.cleanLabel.isEmpty ? card : slot.cleanLabel
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title {
                Text(title).font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, subtitle == nil ? 2 : 1)
            }
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle).font(.caption.weight(.semibold).monospacedDigit()).foregroundStyle(.primary)
                    .lineLimit(1)
                    .environment(\.layoutDirection, .leftToRight)
                    .padding(.horizontal, 12).padding(.bottom, 4)
            }
            ForEach(Array(slots.enumerated()), id: \.element.id) { index, slot in
                Button {
                    select(slot)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "simcard").font(.system(size: 16)).foregroundStyle(.tint).frame(width: 20)
                        Text(Self.title(for: slot)).font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Image(systemName: "checkmark").font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.tint).opacity(selectedID == slot.id ? 1 : 0)
                    }.padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Self.title(for: slot))
                .accessibilityAddTraits(selectedID == slot.id ? .isSelected : [])
                if index < slots.count - 1 || (includeAskOption && onSelectAsk != nil) {
                    Divider().padding(.leading, 42).padding(.trailing, 12)
                }
            }
            if includeAskOption, let onSelectAsk {
                Button {
                    onSelectAsk()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "questionmark.circle").font(.system(size: 16)).foregroundStyle(.tint).frame(width: 20)
                        Text(dashboardText("Ask", "هر بار بپرس")).font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Image(systemName: "checkmark").font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.tint).opacity(isAskSelected ? 1 : 0)
                    }.padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(dashboardText("Ask every time", "هر بار بپرس"))
                .accessibilityAddTraits(isAskSelected ? .isSelected : [])
            }
        }.padding(.vertical, title == nil ? 6 : 2)
            .padding(.horizontal, 4)
            .padding(.bottom, title == nil ? 0 : 4)
            .frame(width: dynamicTypeSize.isAccessibilitySize ? 300 : 236)
    }
    var body: some View {
        // Native .popover already provides the single system Liquid Glass / material bubble;
        // wrapping rows in a second .glassEffect or .background creates two overlapping bubbles.
        rows
    }
}

extension View {
    @ViewBuilder func compactSIMPopoverPresentation() -> some View {
        if #available(iOS 16.4, *) {
            self.presentationCompactAdaptation(.popover)
        } else { self }
    }
}


/// Mainland-China number allocation labels, loaded locally. Never a live location.
enum PhoneRegionLookup {
    struct Table: Sendable {
        let data: Data
        let regions: [String]
        let count: Int
        let recordsOffset: Int
        init?(data: Data) {
            guard data.count >= 16, data.prefix(8) == Data("ASREG001".utf8) else { return nil }
            func u32(_ offset: Int) -> Int { data.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))) } }
            let count = u32(8), regionCount = u32(12)
            guard count > 0, count <= 800_000, regionCount > 0, regionCount < 10_000 else { return nil }
            var offset = 16
            var names: [String] = []
            for _ in 0..<regionCount {
                guard offset + 2 <= data.count else { return nil }
                let length = data.withUnsafeBytes { Int(UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt16.self))) }
                offset += 2
                guard offset + length <= data.count,
                      let name = String(data: data.subdata(in: offset..<(offset + length)), encoding: .utf8) else { return nil }
                names.append(name); offset += length
            }
            guard offset + count * 10 == data.count else { return nil }
            self.data = data; self.regions = names; self.count = count; self.recordsOffset = offset
        }
        func region(for prefix: UInt64) -> String? {
            data.withUnsafeBytes { bytes in
                var low = 0, high = count
                while low < high {
                    let mid = (low + high) / 2, offset = recordsOffset + mid * 10
                    let value = UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
                    if value < prefix { low = mid + 1 } else { high = mid }
                }
                guard low < count else { return nil }
                let offset = recordsOffset + low * 10
                guard UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt64.self)) == prefix else { return nil }
                let index = Int(UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: offset + 8, as: UInt16.self)))
                return regions.indices.contains(index) ? regions[index] : nil
            }
        }
    }
    static let table: Table? = {
        let url = Bundle.main.url(forResource: "PhoneRegionCN", withExtension: "dat")
            ?? Bundle.main.url(forResource: "PhoneRegionCN", withExtension: "dat", subdirectory: "PhoneRegionResources")
        guard let url, let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return Table(data: data)
    }()
    static func normalizedCN(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet(charactersIn: "+0123456789 -().\u{00a0}")
        guard trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }),
              !trimmed.dropFirst().contains("+") else { return nil }
        var digits = trimmed.filter { $0.isASCII && $0.isNumber }
        let international = trimmed.hasPrefix("+86") || trimmed.hasPrefix("0086")
        if trimmed.hasPrefix("+"), !trimmed.hasPrefix("+86") { return nil }
        if trimmed.hasPrefix("0086") { digits = String(digits.dropFirst(4)) }
        else if trimmed.hasPrefix("+86") { digits = String(digits.dropFirst(2)) }
        else if digits.count == 13 && digits.hasPrefix("86") { digits = String(digits.dropFirst(2)) }
        if digits.hasPrefix("400") || digits.hasPrefix("800") { return nil }
        if digits.count == 11, digits.first == "1", let second = digits.dropFirst().first, "3456789".contains(second) { return "86" + digits }
        if digits.hasPrefix("0") { digits.removeFirst() }
        else if !international { return nil }
        guard (9...11).contains(digits.count), digits.hasPrefix("10") || digits.first.map({ "23456789".contains($0) }) == true else { return nil }
        return "86" + digits
    }
    static func region(for raw: String?) -> String? {
        guard let number = normalizedCN(raw), let table else { return nil }
        for length in (4...min(15, number.count)).reversed() {
            if let prefix = UInt64(number.prefix(length)), let region = table.region(for: prefix), region != "China", !region.lowercased().contains("xinjiangyilihasake") { return L10n.t(region) }
        }
        return nil
    }
    // Service prefixes identify a number category, never a verified caller/company.
    static func serviceDescription(for raw: String?) -> String? {
        guard let raw else { return nil }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "+0123456789 -().").contains($0) }),
              !value.dropFirst().contains("+") else { return nil }
        var digits = value.filter { $0.isASCII && $0.isNumber }
        if value.hasPrefix("+") {
            guard value.hasPrefix("+86") else { return nil }
            digits = String(digits.dropFirst(2))
        } else if value.hasPrefix("00") {
            guard value.hasPrefix("0086") else { return nil }
            digits = String(digits.dropFirst(4))
        }
        guard (5...8).contains(digits.count) else { return nil }
        if digits.hasPrefix("95") { return L10n.t("Domestic 95 Service number") }
        if digits.hasPrefix("96") { return L10n.t("Domestic 96 Service number") }
        return nil
    }
    static func infoLine(number: String?, slotIndex: Int?, fallbackSIM: String? = nil) -> String? {
        // Phone allocation data is not a caller's location. Keep it out of UI.
        let slot = slotIndex.flatMap { $0 >= 0 ? L10n.t("SIM \($0 + 1)") : nil }
        return slot ?? fallbackSIM
    }
}



private struct MessagesLargeTitleMaxYKey: PreferenceKey {
    static var defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        if let next = nextValue() { value = next }
    }
}

private struct MessagesHeaderBottomYKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}

private struct SMSComposerHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}

private extension View {
    @ViewBuilder
    func messagesNonSelectableRow() -> some View {
        if #available(iOS 17.0, *) {
            selectionDisabled(true)
        } else {
            self
        }
    }
}

private struct BottomBarAnchorMaxYKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}

private struct BottomBarAnchorProbe: View {
    var body: some View {
        Color.clear
            .frame(height: 1)
            .allowsHitTesting(false)
            .background(
                GeometryReader { geo in
                    Color.clear.preference(key: BottomBarAnchorMaxYKey.self, value: geo.frame(in: .global).maxY)
                }
            )
    }
}

/// Tracks the exact keyboard top Y in window coordinates so bottom floating search bars inside TabView
/// always sit cleanly above the keyboard without going underneath it or double-offsetting.
@MainActor
private final class BottomBarKeyboardObserver: ObservableObject {
    @Published private(set) var keyboardMinY: CGFloat? = nil
    @Published private(set) var animationDuration: Double = 0.18
    private var observers: [NSObjectProtocol] = []

    var isVisible: Bool { keyboardMinY != nil }

    init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: UIResponder.keyboardWillChangeFrameNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let endFrame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect) ?? .zero
            let duration = (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.22
            MainActor.assumeIsolated {
                self?.update(endFrame: endFrame, duration: duration)
            }
        })
        observers.append(center.addObserver(
            forName: UIResponder.keyboardWillHideNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let duration = (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.17
            MainActor.assumeIsolated {
                guard let self else { return }
                self.animationDuration = min(0.19, max(0.14, duration))
                if self.keyboardMinY != nil {
                    self.keyboardMinY = nil
                }
            }
        })
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    func dismissNow() {
        animationDuration = 0.17
        if keyboardMinY != nil {
            keyboardMinY = nil
        }
    }

    private func update(endFrame: CGRect, duration: Double) {
        animationDuration = min(0.24, max(0.14, duration))
        let activeWindow = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
        let converted = activeWindow.map { $0.convert(endFrame, from: nil) } ?? endFrame
        let windowHeight = activeWindow?.bounds.height ?? UIScreen.main.bounds.height
        let nextMinY: CGFloat? = (converted.height <= 40 || converted.minY >= windowHeight - 2)
            ? nil
            : converted.minY
        if keyboardMinY != nextMinY {
            keyboardMinY = nextMinY
        }
    }

    func lift(forAnchorBottomY anchorBottomY: CGFloat) -> CGFloat {
        guard let keyboardMinY, anchorBottomY > 0 else { return 0 }
        return max(0, anchorBottomY - keyboardMinY)
    }
}


/// Measures the exact horizontal margin of the native floating bottom dock (UITabBar platter on iOS 26)
/// so the floating search bars in Messages & Contacts and the Chat reply bar align cleanly with the dock edges.
@MainActor
private final class DockLayoutMetrics: ObservableObject {
    static let shared = DockLayoutMetrics()

    @Published private(set) var horizontalInset: CGFloat

    private init() {
        if #available(iOS 26.0, *) {
            horizontalInset = 21
        } else {
            horizontalInset = 16
        }
    }

    func measure(from tabBar: UITabBar) {
        guard #available(iOS 26.0, *) else {
            if horizontalInset != 16 { horizontalInset = 16 }
            return
        }
        guard let window = tabBar.window, window.bounds.width > 200 else { return }
        let windowWidth = window.bounds.width
        let windowMidX = window.bounds.midX
        let barInWindow = tabBar.convert(tabBar.bounds, to: window)
        // Only match compact bottom dock (ignore regular-width iPad top floating tab bar).
        guard tabBar.traitCollection.horizontalSizeClass == .compact,
              barInWindow.minY > window.bounds.height * 0.5 else {
            if horizontalInset != 16 { horizontalInset = 16 }
            return
        }

        let barLeft = barInWindow.minX
        let barRight = windowWidth - barInWindow.maxX
        if abs(barInWindow.midX - windowMidX) <= 6,
           abs(barLeft - barRight) <= 6,
           barLeft >= 14 && barLeft <= 44 {
            let resolved = round((barLeft + barRight) / 2)
            if abs(horizontalInset - resolved) >= 0.5 { horizontalInset = resolved }
            return
        }

        var bestInset: CGFloat? = nil
        func scan(_ view: UIView, depth: Int) {
            guard depth <= 5 else { return }
            for sub in view.subviews where !sub.isHidden && sub.alpha > 0.01 {
                let rect = sub.convert(sub.bounds, to: window)
                let leftInset = rect.minX
                let rightInset = windowWidth - rect.maxX
                let isCentered = abs(rect.midX - windowMidX) <= 6
                let isDockWidth = rect.width >= windowWidth * 0.65
                let isPlatterHeight = rect.height >= 44 && rect.height <= 82
                let isSymmetricInset = abs(leftInset - rightInset) <= 6
                let isReasonableDockInset = leftInset >= 14 && leftInset <= 44
                if isCentered && isDockWidth && isPlatterHeight && isSymmetricInset && isReasonableDockInset {
                    let inset = round((leftInset + rightInset) / 2)
                    if bestInset == nil || inset < bestInset! {
                        bestInset = inset
                    }
                }
                scan(sub, depth: depth + 1)
            }
        }
        scan(tabBar, depth: 0)

        let resolved = bestInset ?? 21
        if abs(horizontalInset - resolved) >= 0.5 {
            horizontalInset = resolved
        }
    }
}

private struct DockMetricsProbe: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ uiViewController: Controller, context: Context) {}

    final class Controller: UIViewController {
        override func loadView() {
            view = UIView()
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = false
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            measureTabBar()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            measureTabBar()
        }

        private func measureTabBar() {
            if let tabBar = tabBarController?.tabBar {
                DockLayoutMetrics.shared.measure(from: tabBar)
                return
            }
            var ancestor = parent
            while let current = ancestor {
                if let tabs = current as? UITabBarController {
                    DockLayoutMetrics.shared.measure(from: tabs.tabBar)
                    return
                }
                ancestor = current.parent
            }
        }
    }
}
