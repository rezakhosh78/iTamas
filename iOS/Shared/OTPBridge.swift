import Foundation
import AuthenticationServices
import CryptoKit

enum SMSVerificationCodeExtractor {
    private static let strongKeywordPattern = #"(?:رمز\s*دوم\s*(?:پویا\s*)?کارت|شناسه\s*یک\s*بار\s*مصرف|گذرواژه\s*(?:پویا|یک\s*بار\s*مصرف)|کلمه\s*عبور\s*(?:پویا|یک\s*بار\s*مصرف|موقت)|کد\s*(?:صحت\s*سنجی|اعتبار\s*سنجی|دو\s*مرحله\s*ای|یک\s*بار\s*مصرف)|رمز\s*(?:تراکنش|خرید|اینترنتی)\s*پویا|(?:mfa|2fa|one[ -]?time|sign[ -]?in|authentication)\s*(?:pin|passcode|token)|رمز\s*(?:التحقق|الدخول)|رمز\s*(?:دوم\s*)?(?:پویا|یک\s*بار\s*مصرف|موقت|ورود|تایید(?:یه)?|احراز|امنیتی|اینترنتی|تراکنش|خرید|پرداخت|انتقال|بانکی|دسترسی|محرمانه|کارت|همراه\s*بانک|موبایل\s*بانک|اینترنت\s*بانک|التحقق)|رمز\s*دوم|رمز\s*عبور\s*(?:موقت|یک\s*بار\s*مصرف|پویا|ورود)|کد\s*(?:[4-8]\s*رقمی\s*)?(?:تایید(?:یه)?|ورود|فعال\s*سازی|امنیتی|احراز(?:\s*هویت)?|اعتبار\s*سنجی|یک\s*بار\s*مصرف|موقت|پویا|ثبت\s*نام|تغییر\s*رمز|بازیابی|فراموشی|دسترسی|محرمانه|پیامکی|اختصاصی|تراکنش|پرداخت|خرید|انتقال|پین|دوم|شماره|موبایل|حساب|سرویس|اصالت)|شماره\s*تایید|شناسه\s*تایید|گذرواژه\s*(?:موقت|یک\s*بار\s*مصرف|پویا|ورود)|پین\s*کد|کود\s*(?:التحقق|التفعیل)|رقم\s*التحقق|(?<![\u0600-\u06FF])پویا(?=\s*[:=\-\n])|verification\s*(?:code|pin|number)|security\s*(?:code|pin)|confirmation\s*(?:code|pin|number)|confirm(?:ation)?\s*code|validation\s*code|check\s*code|dynamic\s*code|log[- ]?in\s*(?:code|pin)|sign[- ]?in\s*(?:code|pin)|auth(?:entication)?\s*(?:code|pin)|access\s*(?:code|pin)|activation\s*(?:code|pin)|recovery\s*(?:code|pin)|reset\s*(?:code|pin)|registration\s*code|temporary\s*(?:code|password|passcode|pin)|one[- ]?time\s*(?:code|password|passcode|pin)|doğrulama\s*kodu|onay\s*kodu|güvenlik\s*kodu|(?<![A-Za-z])(?:passcode|otp|2fa|mfa|captcha)(?![A-Za-z])|(?:whatsapp|telegram|instagram|facebook|google|apple(?:\s*id)?|microsoft|twitter|signal|snapchat|uber|tiktok|discord|linkedin|amazon|paypal|binance|steam(?:\s*guard)?|snapp|digikala|divar|tapsi|blu|rubika|eitaa|bale|soroush)\s*(?:code|pin|otp)|验证码|校验码|动态码|确认码)"#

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

    private static let explicitToken = try? NSRegularExpression(
        pattern: "(?:" + strongKeywordPattern + #")\s*(?:شما|عبارت است از|is)?[\s:：=#–\-]*([A-Z0-9]{4,8}|[0-9](?:[ \t\-][0-9]){3,7}|[0-9]{2}(?:[ \t\-][0-9]{2}){2,3})(?![A-Z0-9]|[ \t\-][0-9])"#,
        options: [.caseInsensitive])
    private static let excludedLabel = try? NSRegularExpression(
        pattern: #"(?:شماره\s*(?:کارت|حساب|سفارش|مرجع|پیگیری|تراکنش)|کد\s*(?:پستی|رهگیری|پیگیری|تخفیف|ملی|سفارش|مرجع|دعوت|مشتری)|مبلغ|موجودی|مانده|پیگیری|رهگیری|کارت|سفارش|order|tracking|invoice|reference|amount|card|balance|postal|discount|promo|zip)(?:\s*(?:number|no\.?|id|code|ending in))?[\s:#=\-]*$"#,
        options: [.caseInsensitive])

    static func preferred(body: String, hint: String?) -> String? {
        if let code = extract(from: body) { return code }
        guard let hint, !hint.isEmpty else { return nil }
        let norm = normalizeUTF16Preserving(body).trimmingCharacters(in: .whitespacesAndNewlines)
        let token = normalizeUTF16Preserving(hint)
        guard norm == token, token.range(of: #"^[0-9]{4,8}$"#, options: .regularExpression) != nil else { return nil }
        return token
    }

    static func match(in text: String) -> (code: String, range: NSRange)? {
        guard !text.isEmpty, text.utf8.count <= 16384 else { return nil }
        let norm = normalizeUTF16Preserving(text)
        let nsNorm = norm as NSString
        let total = nsNorm.length
        let full = NSRange(location: 0, length: total)

        // Tier 0a: WebOTP RFC format (@domain.tld #123456)
        if let m = webOTPRegex?.firstMatch(in: norm, options: [], range: full),
           OTPBridge.domain(norm, code: nsNorm.substring(with: m.range(at: 1))) != nil {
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
        // A labelled split or alphanumeric token outranks unrelated numeric substrings.
        if let explicitToken {
            for m in explicitToken.matches(in: norm, range: full) {
                let r = m.range(at: 1)
                let raw = nsNorm.substring(with: r)
                let token = String(raw.filter { !$0.isWhitespace && $0 != "-" })
                guard token.filter({ $0.isNumber }).count >= 2 else { continue }
                if token.allSatisfy({ $0.isNumber }) {
                    guard raw != token, isValidCandidate(nsNorm, range: r, digits: token, isGrouped: false) else { continue }
                } else {
                    guard raw == raw.uppercased(), !raw.contains("-") else { continue }
                }
                return (token, r)
            }
        }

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
            let context = nsNorm.substring(with: NSRange(location: max(0, s - 55), length: min(55, s)))
            if excludedLabel?.firstMatch(in: context, range: NSRange(context.startIndex..., in: context)) != nil,
               context.range(of: #"رمز\s*دوم\s*(?:پویا\s*)?کارت[\s:=]*$"#, options: .regularExpression) == nil { continue }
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

/// One file per delivery. The identity store receives only a label and opaque key.
enum OTPBridge {
    struct Entry: Codable, Equatable, Sendable {
        let key: String
        let code: String
        let sender: String
        let domain: String?
        let date: Date
        func usable(at now: Date) -> Bool {
            let age = now.timeIntervalSince(date)
            return age >= -30 && age < 300
        }
    }

    static let event = "com.itamas.otp.completed.v1"

    static func key(_ id: String) -> String {
        SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func domain(_ body: String, code: String) -> String? {
        let normalizedBody = body.map { c -> Character in
            if c.isNumber, let digit = c.wholeNumberValue, digit < 10 { return Character(String(digit)) }
            return c
        }
        let line = String(String(normalizedBody).split(whereSeparator: { $0.isNewline }).last ?? "")
            .trimmingCharacters(in: .whitespaces)
        let parts = line.split(whereSeparator: { $0.isWhitespace })
        guard parts.count == 2, parts[0].first == "@", String(parts[1]) == "#" + code else { return nil }
        let host = parts[0].dropFirst().lowercased()
        guard host.utf8.count <= 253,
              host.range(of: #"^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$"#,
                         options: .regularExpression) != nil else { return nil }
        return host
    }

    static var directory: URL? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "iTamasWidgetAppGroup") as? String,
              !group.isEmpty, let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
        else { return nil }
        var dir = root.appendingPathComponent("OTP-v1", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                    attributes: [.protectionKey: FileProtectionType.complete])
                var flags = URLResourceValues()
                flags.isExcludedFromBackup = true
                try dir.setResourceValues(flags)
            } catch { return nil }
        }
        return dir
    }

    static func files(_ ext: String) -> [URL] {
        guard let dir = directory else { return [] }
        return ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == ext }
    }

    static func entries() -> [Entry] {
        let now = Date()
        return files("otp").compactMap { url -> Entry? in
            guard let data = try? Data(contentsOf: url),
                  let item = try? JSONDecoder().decode(Entry.self, from: data),
                  url.deletingPathExtension().lastPathComponent == item.key else { return nil }
            guard item.usable(at: now),
                  !FileManager.default.fileExists(atPath: url.deletingPathExtension().appendingPathExtension("ack").path), !FileManager.default.fileExists(atPath:
                    url.deletingPathExtension().appendingPathExtension("used").path) else {
                try? FileManager.default.removeItem(at: url)
                return nil
            }
            return item
        }.sorted { $0.date > $1.date }
    }

    @available(iOS 18, *)
    static func clean() {
        for url in files("ack") {
            if let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               Date().timeIntervalSince(date) > 360 { try? FileManager.default.removeItem(at: url) }
        }
        guard !files("otp").isEmpty else { return }
        ASCredentialIdentityStore.shared.getState { state in
            if state.isEnabled { refreshIndex() }
            else { for url in files("otp") { try? FileManager.default.removeItem(at: url) } }
        }
    }

    static func publish(_ items: [Entry], completion: @escaping @Sendable () -> Void = {}) {
        guard #available(iOS 18, *), !items.isEmpty else { completion(); return }
        ASCredentialIdentityStore.shared.getState { state in
            guard state.isEnabled, let dir = directory else { completion(); return }
            for item in items where item.usable(at: Date()) {
                let base = dir.appendingPathComponent(item.key)
                guard !FileManager.default.fileExists(atPath: base.appendingPathExtension("used").path),
                      !FileManager.default.fileExists(atPath: base.appendingPathExtension("ack").path),
                      let data = try? JSONEncoder().encode(item) else { continue }
                try? data.write(to: base.appendingPathExtension("otp"), options: [.atomic, .completeFileProtection])
            }
            refreshIndex(completion: completion)
        }
    }

    @available(iOS 18, *)
    static func refreshIndex(completion: @escaping @Sendable () -> Void = {}) {
        let identities: [any ASCredentialIdentity] = entries().compactMap { item -> (any ASCredentialIdentity)? in
            guard let domain = item.domain else { return nil }
            return ASOneTimeCodeCredentialIdentity(
                serviceIdentifier: ASCredentialServiceIdentifier(identifier: domain, type: .domain),
                label: item.sender, recordIdentifier: item.key)
        }
        ASCredentialIdentityStore.shared.replaceCredentialIdentities(identities) { _, _ in completion() }
    }

    static func entry(id: String, sender: String, body: String, hint: String?, date: Date) -> Entry? {
        guard date > Date().addingTimeInterval(-300), !body.isEmpty, body.utf8.count <= 16384,
              let code = SMSVerificationCodeExtractor.preferred(body: body, hint: hint) else { return nil }
        return Entry(key: key(id), code: code, sender: String(sender.prefix(64)),
                     domain: domain(body, code: code), date: date)
    }

    @available(iOS 18, *)
    static func completed(_ item: Entry, expired: Bool) {
        guard !expired, let dir = directory else { return }
        let base = dir.appendingPathComponent(item.key)
        do {
            try Data().write(to: base.appendingPathExtension("used"), options: [.atomic, .completeFileProtection])
        } catch { return }
        try? FileManager.default.removeItem(at: base.appendingPathExtension("otp"))
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(event as CFString), nil, nil, true)
        refreshIndex()
    }
}
