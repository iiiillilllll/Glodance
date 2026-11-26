import AppKit

enum FlexibleFocusTests {
    static func run(directory: URL) -> [String: Bool] {
        var results: [String: Bool] = [:]
        func test(_ name: String, _ body: () throws -> Bool) {
            do { results["flex_" + name] = try body() } catch { results["flex_" + name] = false }
        }
        func preferences(_ name: String) -> FocusPreferences {
            FocusPreferences(storageURL: directory.appendingPathComponent(name + "/preferences.json"))
        }
        func fakeApp(_ name: String, id: String) throws -> URL {
            let url = directory.appendingPathComponent(name + ".app")
            let contents = url.appendingPathComponent("Contents")
            try FileManager.default.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
            let plist: [String: Any] = ["CFBundleIdentifier":id,"CFBundleName":name,"CFBundleExecutable":"Test","CFBundlePackageType":"APPL"]
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
            let executable = contents.appendingPathComponent("MacOS/Test")
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
            return url
        }
        test("one_target_replaces_previous_and_survives_relaunch") {
            let a = try fakeApp("Editor A", id:"test.editor.a"), b = try fakeApp("Editor B", id:"test.editor.b")
            let p = preferences("selection")
            try p.selectApplication(at:a)
            let first = p.application.bundleID == "test.editor.a"
            try p.selectApplication(at:b)
            let restored = FocusPreferences(storageURL:p.storageURL)
            return first && restored.application.bundleID == "test.editor.b" && restored.application.resolvedURL?.standardizedFileURL.path == b.standardizedFileURL.path
                && AppAccessPolicy.allows(bundleID:"test.editor.b",targetAppID:restored.application.bundleID)
                && !AppAccessPolicy.allows(bundleID:"test.editor.a",targetAppID:restored.application.bundleID)
                && !AppAccessPolicy.allows(bundleID:"com.literatureandlatte.scrivener3",targetAppID:restored.application.bundleID)
        }
        test("invalid_target_preserves_selection") {
            let p = preferences("invalid-target")
            let a = try fakeApp("Valid Editor", id:"test.editor.valid")
            try p.selectApplication(at:a)
            let before = try Data(contentsOf:p.storageURL)
            let own = try fakeApp("Self", id:"kr.personal.glodance.flex")
            for url in [directory, own, directory.appendingPathComponent("missing.app")] {
                do { try p.selectApplication(at:url); return false } catch {}
            }
            return try before == Data(contentsOf:p.storageURL)
        }
        test("duration_boundaries_roundtrip_and_invalid_preservation") {
            let p = preferences("minutes")
            for minutes in [1,30,45,120,720] {
                try p.setLoginMinutes(minutes)
                guard FocusPreferences(storageURL:p.storageURL).loginMinutes == minutes else { return false }
            }
            let before = try Data(contentsOf:p.storageURL)
            for minutes in [-1,0,721,Int.max] {
                do { try p.setLoginMinutes(minutes); return false } catch {}
            }
            return try p.loginMinutes == 720 && before == Data(contentsOf:p.storageURL)
        }
        test("corrupt_preferences_are_not_overwritten") {
            let p = preferences("corrupt")
            try FileManager.default.createDirectory(at:p.storageURL.deletingLastPathComponent(),withIntermediateDirectories:true)
            let original=Data("broken".utf8);try original.write(to:p.storageURL)
            let loaded=FocusPreferences(storageURL:p.storageURL)
            do { try loaded.setLoginMinutes(20);return false } catch {}
            return try loaded.loadError != nil && original == Data(contentsOf:p.storageURL)
        }
        test("save_failure_does_not_change_preferences") {
            let file=directory.appendingPathComponent("file-not-directory")
            try Data().write(to:file)
            let p=FocusPreferences(storageURL:file.appendingPathComponent("preferences.json"))
            do { try p.setLoginMinutes(60);return false } catch {}
            return p.loginMinutes == 30
        }
        let first=LoginSessionIdentity(bootUUID:"flex-boot",securitySessionID:1)
        let second=LoginSessionIdentity(bootUUID:"flex-boot",securitySessionID:2)
        let third=LoginSessionIdentity(bootUUID:"flex-boot",securitySessionID:3)
        let base=Date(timeIntervalSince1970:1_800_000_000)
        test("long_timer_resume_sleep_and_next_login_settings") {
            let c=LoginFocusController(storageURL:directory.appendingPathComponent("long/login.json"))
            c.configuredDuration=5400
            try c.armForNextLogin(session:first,now:base,clock:10)
            guard try c.request(session:second,now:base,clock:20)?.duration == 5400 else { return false }
            guard try c.begin(session:second,now:base,clock:20) == 5400 else { return false }
            c.configuredDuration=60
            guard try c.request(session:second,now:base,clock:620)?.duration == 4800 else { return false }
            try c.setPaused(true,session:second,now:base,clock:620)
            let restored=LoginFocusController(storageURL:c.storageURL);restored.configuredDuration=120
            guard try restored.request(session:second,now:base,clock:9000)?.duration == 4800 else { return false }
            try restored.setPaused(false,session:second,now:base,clock:9000)
            guard try restored.begin(session:second,now:base,clock:9010) == 4790 else { return false }
            guard try restored.request(session:third,now:base,clock:9010)?.duration == 120 else { return false }
            return try restored.begin(session:third,now:base,clock:9010) == 120
        }
        test("one_and_maximum_duration_expire_once") {
            for seconds in [60.0,43200.0] {
                let c=LoginFocusController(storageURL:directory.appendingPathComponent("bounds-\(Int(seconds))/login.json"))
                c.configuredDuration=seconds
                try c.armForNextLogin(session:first,now:base,clock:0)
                guard try c.begin(session:second,now:base,clock:10) == seconds else { return false }
                guard try c.request(session:second,now:base,clock:10+seconds-0.5)?.duration == 0.5 else { return false }
                guard try c.completeIfExpired(session:second,now:base,clock:10+seconds) else { return false }
                guard try c.request(session:second,now:base,clock:20+seconds) == nil else { return false }
            }
            return true
        }
        test("engine_does_not_cap_at_thirty_minutes") {
            let e=SessionEngine(store:SessionStore(storageURL:directory.appendingPathComponent("engine.json")))
            e.startLoginCountdown(remaining:5400,now:base,clock:100,awakeClock:10)
            _=e.tick(now:base.addingTimeInterval(1800),clock:1900,awakeClock:1810)
            return e.isRunning && e.remaining == 3600 && !e.canUserStop
        }
        test("automatic_recording_follows_selected_app") {
            let e=AutomaticRecordingEngine(store:SessionStore(storageURL:directory.appendingPathComponent("automatic.json")))
            e.targetAppName="Editor B"
            e.update(isTargetAppFrontmost:true,idleSeconds:0,isSuspended:false,focusSessionRunning:false,now:base,clock:100)
            e.update(isTargetAppFrontmost:true,idleSeconds:0,isSuspended:false,focusSessionRunning:false,now:base.addingTimeInterval(5),clock:105)
            let recording=e.isRecording && e.statusText.contains("Editor B")
            e.update(isTargetAppFrontmost:false,idleSeconds:0,isSuspended:false,focusSessionRunning:false,now:base.addingTimeInterval(6),clock:106)
            return recording && !e.isRecording && e.statusText.contains("Editor B")
        }
        return results
    }
}
