// main.swift — VoiceSelect 選聲案例測試（swiftc 直跑，不經 Xcode）
// 用法：swiftc VoiceSelect.swift main.swift -o voicetest && ./voicetest
// 全部案例通過時結束碼 0，任一失敗為 1。
// 案例來源：太太 iPhone 真機聲音清單（2026-12-21 截圖，speechVoices
// 順序、全預設品質）＋ v202 新增三組清單（Eddy 前置／只有 yue-CN／
// 含 premium）。identifier 為測試固件：一般聲音用 com.apple.voice.*
// 形式，Eddy／Flo／Grandma／Grandpa 按 Claude 覆核推測用
// com.apple.eloquence.* 形式（真機實際 identifier 待建置 16 家長頁
// 「朗讀聲音檢查」的 chosenFor 回報核實）。與 hidden_files 查修目錄的
// case-table-v202.py 為同一案例表的 Python 鏡像，兩邊結果須一致。
import Foundation

typealias VS = VoiceSelect.VoiceSnapshot
func V(_ lang: String, _ name: String, _ q: Int, _ id: String) -> VS {
    // name 只作固件標籤（VoiceSnapshot 本身不含 name，斷言以 identifier 為準）
    _ = name
    return VS(language: lang, identifier: id, qualityRank: q)
}

let ID_SINJI = "com.apple.voice.compact.yue-HK.Sinji"
let ID_MEIJIA = "com.apple.voice.compact.zh-TW.Meijia"
let ID_TINGTING = "com.apple.voice.compact.zh-CN.Tingting"
let ID_EDDY_TW = "com.apple.eloquence.zh-TW.Eddy"
let ID_EDDY_CN = "com.apple.eloquence.zh-CN.Eddy"
let ID_YUECN = "com.apple.voice.compact.yue-CN.YueCN"
let ID_MEIJIA_PREMIUM = "com.apple.voice.premium.zh-TW.Meijia"

// 真機清單（截圖順序，全 default 品質 q=0）
let DEVICE: [VS] = [
    V("yue-HK", "Sinji", 0, ID_SINJI),
    V("zh-TW", "Meijia", 0, ID_MEIJIA),
    V("zh-CN", "Tingting", 0, ID_TINGTING),
    V("zh-CN", "Eddy", 0, ID_EDDY_CN),
    V("zh-TW", "Eddy", 0, ID_EDDY_TW),
    V("zh-CN", "Flo", 0, "com.apple.eloquence.zh-CN.Flo"),
    V("zh-TW", "Flo", 0, "com.apple.eloquence.zh-TW.Flo"),
    V("zh-CN", "Grandma", 0, "com.apple.eloquence.zh-CN.Grandma"),
    V("zh-TW", "Grandma", 0, "com.apple.eloquence.zh-TW.Grandma"),
    V("zh-CN", "Grandpa", 0, "com.apple.eloquence.zh-CN.Grandpa"),
]
let NO_MAN = DEVICE.filter { VoiceSelect.voiceFamily(of: VoiceSelect.normalizedLang($0.language)) != "cmn" }
let NO_YUE = DEVICE.filter { VoiceSelect.voiceFamily(of: VoiceSelect.normalizedLang($0.language)) != "yue" }
let ENH: [VS] = DEVICE.map { $0.identifier == ID_MEIJIA ? V("zh-TW", "Meijia", 1, ID_MEIJIA) : $0 }
// (a) zh-TW／zh-CN 池內 Eddy（eloquence）排在 Meijia／Tingting 前面
let EDDY_FIRST: [VS] = [
    V("yue-HK", "Sinji", 0, ID_SINJI),
    V("zh-TW", "Eddy", 0, ID_EDDY_TW),
    V("zh-CN", "Eddy", 0, ID_EDDY_CN),
    V("zh-TW", "Meijia", 0, ID_MEIJIA),
    V("zh-CN", "Tingting", 0, ID_TINGTING),
]
// (b) 裝置只有 yue-CN 粵語聲音（另有國語聲音）
let ONLY_YUECN: [VS] = [
    V("yue-CN", "YueCN", 0, ID_YUECN),
    V("zh-TW", "Meijia", 0, ID_MEIJIA),
    V("zh-CN", "Tingting", 0, ID_TINGTING),
]
// (c) 含 premium 品質國語聲音（排在清單最後，default 的 Meijia 在前）
let PREMIUM: [VS] = DEVICE + [V("zh-TW", "Meijia", 2, ID_MEIJIA_PREMIUM)]
// (c2) premium 的 eloquence 對 default 的一般聲音：品質先行，仍選 premium
let PREMIUM_ELOQ: [VS] = [
    V("zh-TW", "Eddy", 2, ID_EDDY_TW),
    V("zh-TW", "Meijia", 0, ID_MEIJIA),
]

struct Case {
    let label: String
    let req: String
    let voices: [VS]
    let expectId: String? // nil = 期望選不到（呼叫端走缺聲掛鉤）
}
let CASES: [Case] = [
    Case(label: "原1", req: "zh-TW", voices: DEVICE, expectId: ID_MEIJIA),
    Case(label: "原2", req: "zh-tw", voices: DEVICE, expectId: ID_MEIJIA),
    Case(label: "原3", req: "zh-CN", voices: DEVICE, expectId: ID_TINGTING),
    Case(label: "原4", req: "zh-HK", voices: DEVICE, expectId: ID_SINJI),
    Case(label: "原5", req: "yue-HK", voices: DEVICE, expectId: ID_SINJI),
    Case(label: "原6", req: "yue", voices: DEVICE, expectId: ID_SINJI),
    Case(label: "原7", req: "zh", voices: DEVICE, expectId: ID_MEIJIA),
    Case(label: "原8", req: "cmn", voices: DEVICE, expectId: ID_MEIJIA),
    Case(label: "原9", req: "zh-Hans-CN", voices: DEVICE, expectId: ID_TINGTING),
    Case(label: "原10 裝置無國語聲", req: "zh-TW", voices: NO_MAN, expectId: nil),
    Case(label: "原11 裝置無粵語聲", req: "zh-HK", voices: NO_YUE, expectId: nil),
    Case(label: "原12 Meijia 為 enhanced", req: "zh-TW", voices: ENH, expectId: ID_MEIJIA),
    Case(label: "新a Eddy 前置（國語 TW）", req: "zh-TW", voices: EDDY_FIRST, expectId: ID_MEIJIA),
    Case(label: "新a2 Eddy 前置（國語 CN）", req: "zh-CN", voices: EDDY_FIRST, expectId: ID_TINGTING),
    Case(label: "新b 只有 yue-CN 請求 zh-HK", req: "zh-HK", voices: ONLY_YUECN, expectId: ID_YUECN),
    Case(label: "新b2 只有 yue-CN 請求 yue-HK", req: "yue-HK", voices: ONLY_YUECN, expectId: ID_YUECN),
    Case(label: "新c 含 premium 國語聲音", req: "zh-TW", voices: PREMIUM, expectId: ID_MEIJIA_PREMIUM),
    Case(label: "新c2 premium eloquence 對 default 一般", req: "zh-TW", voices: PREMIUM_ELOQ, expectId: ID_EDDY_TW),
]

var fails = 0
for c in CASES {
    let got = VoiceSelect.selectVoice(reqRaw: c.req, voices: c.voices)
    let ok = got?.identifier == c.expectId
    if !ok { fails += 1 }
    print("\(ok ? "PASS" : "FAIL") | \(c.label) req=\(c.req) -> \(got?.identifier ?? "nil") (expect \(c.expectId ?? "nil"))")
}
print("TOTAL \(CASES.count) FAIL \(fails)")
exit(fails == 0 ? 0 : 1)
