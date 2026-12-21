// VoiceSelect.swift — 《字字有故事》iOS 外殼選聲純邏輯（獨立抽取，供測試）
//
// 本檔是 WebView.swift 內 Coordinator 的 selectVoice／normalizedLang／
// voiceFamily／seriesRank 及 VoiceSnapshot 的逐行對應抽取，不依賴
// UIKit／AVFoundation（聲音以 VoiceSnapshot 值型別表示），可在 macOS
// 雲端流程以 swiftc 連同同目錄 main.swift 直接編譯執行案例測試，不必
// 經 Xcode 工程：
//   swiftc VoiceSelect.swift main.swift -o voicetest && ./voicetest
// 注意：本檔不屬於 App 的 Xcode target（project.pbxproj 為手寫維護，未
// 加入本檔），App 實際運行的是 WebView.swift 內的同一邏輯；修改選聲
// 邏輯時兩處必須同步，案例表（main.swift 與查修報告目錄的
// case-table-v202.py 鏡像）亦然。
import Foundation

enum VoiceSelect {
    struct VoiceSnapshot {
        let language: String
        let identifier: String
        /// 品質三級：premium=2、enhanced=1、default=0。
        let qualityRank: Int
    }

    static func normalizedLang(_ s: String) -> String {
        return s.lowercased().replacingOccurrences(of: "_", with: "-")
    }

    static func voiceFamily(of normalized: String) -> String {
        if normalized.hasPrefix("yue") || normalized.hasPrefix("zh-hk") { return "yue" }
        if normalized.hasPrefix("zh") || normalized.hasPrefix("cmn") { return "cmn" }
        if normalized.hasPrefix("en") { return "en" }
        return "other"
    }

    /// 聲音系列排名：一般系統聲音（com.apple.voice.*，如 Meijia、
    /// Tingting、Sinji）優先；identifier 含 eloquence 或
    /// speech.synthesis.voice 的系列（Eddy、Flo、Grandma、Grandpa 等，
    /// 風格特殊）排最後。回傳值大者優先。
    static func seriesRank(of identifier: String) -> Int {
        let id = identifier.lowercased()
        if id.contains("eloquence") || id.contains("speech.synthesis.voice") { return 0 }
        return 1
    }

    /// 純邏輯選聲（可獨立測試）：在 voices 中按請求語言選一，不合族不選。
    /// 步驟：1) 精確語言；2) 同族其他地區（次序寫死）；3) 同族任何聲音。
    /// 粵語族與國語族嚴格分開、絕不互借；族內無聲回傳 nil。
    /// 池內排名：先品質三級，其次一般系列優先，同分取清單先出現者。
    static func selectVoice(reqRaw: String, voices: [VoiceSnapshot]) -> VoiceSnapshot? {
        let req = normalizedLang(reqRaw.trimmingCharacters(in: .whitespaces))
        if req.isEmpty { return nil }
        let fam = voiceFamily(of: req)
        if fam == "other" { return nil }
        func codeOf(_ v: VoiceSnapshot) -> String { normalizedLang(v.language) }
        func sameCode(_ a: String, _ b: String) -> Bool {
            if a == b { return true }
            // 粵語在 iOS 上以 yue-HK 標示、請求多用 zh-HK：視為同碼
            let yueCodes: Set<String> = ["yue-hk", "zh-hk"]
            return yueCodes.contains(a) && yueCodes.contains(b)
        }
        func pick(from pool: [VoiceSnapshot]) -> VoiceSnapshot? {
            return pool.enumerated().max { a, b in
                if a.element.qualityRank != b.element.qualityRank {
                    return a.element.qualityRank < b.element.qualityRank
                }
                let sa = seriesRank(of: a.element.identifier)
                let sb = seriesRank(of: b.element.identifier)
                if sa != sb { return sa < sb }
                return a.offset > b.offset
            }?.element
        }
        // 1) 精確語言
        let exact = voices.filter { voiceFamily(of: codeOf($0)) == fam && sameCode(codeOf($0), req) }
        if let v = pick(from: exact) { return v }
        // 2) 同族其他地區，次序寫死不依賴清單順序；請求帶地區／書體提示
        // （-cn／hans 或 -tw／hant）時該地區先行，否則國語族預設 zh-TW 先行
        let order: [String]
        switch fam {
        case "cmn":
            if req.hasSuffix("-cn") || req.contains("hans") { order = ["zh-cn", "zh-tw"] }
            else { order = ["zh-tw", "zh-cn"] }
        case "yue": order = ["yue-hk", "zh-hk"]
        default: order = []
        }
        for code in order {
            let pool = voices.filter { voiceFamily(of: codeOf($0)) == fam && sameCode(codeOf($0), code) }
            if let v = pick(from: pool) { return v }
        }
        // 3) 同族最後後備：既定次序全部落空時取同族任何聲音
        // （例如裝置只有 yue-CN 粵語聲音、請求 zh-HK），仍然絕不跨族；
        // 英文族原有的「同系任取」亦由此步涵蓋。
        let famPool = voices.filter { voiceFamily(of: codeOf($0)) == fam }
        if let v = pick(from: famPool) { return v }
        return nil
    }
}
