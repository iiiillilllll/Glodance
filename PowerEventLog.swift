import Foundation

/// Bounded local diagnostics for power transitions and quit classification only.
/// Never records input, document content/titles, or other applications.
final class PowerEventLog {
    let url: URL
    init(url: URL? = nil) {
        self.url = url ?? FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
            .appendingPathComponent("GlodanceFlex/power-events.jsonl")
    }
    func append(_ event: String, fields: [String:String] = [:]) {
        var record=fields
        record["event"]=event
        record["time"]=ISO8601DateFormatter().string(from:Date())
        record["version"]=Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "test"
        guard let data=try? JSONSerialization.data(withJSONObject:record,options:[.sortedKeys]),
              let line=String(data:data,encoding:.utf8) else { return }
        do {
            let prior=(try? String(contentsOf:url,encoding:.utf8)) ?? ""
            var lines=Array(prior.split(separator:"\n").suffix(199)).map(String.init)
            lines.append(line)
            try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
            try (lines.joined(separator:"\n")+"\n").write(to:url,atomically:true,encoding:.utf8)
        } catch { /* Diagnostics never prevent sleep, shutdown, or focus. */ }
    }
}
