import Darwin
import Foundation
import Testing
@testable import DonDep

private let monthAgo = Date.now.addingTimeInterval(-30 * 86_400)

/// A home with the caches of Maven, NuGet, Gradle, the Android SDK, Dart, Hex, Ivy, sbt, RubyGems, Puppeteer and
/// Playwright laid out as the tools write them, and beside them what must never be offered: settings, keys,
/// installed gems, locally published artifacts.
private func developerHome() throws -> TemporaryDirectory {
    let home = try TemporaryDirectory()
    for path in [".m2/repository/org/apache/commons/commons-lang3/3.14.0/commons-lang3-3.14.0.jar",
                 ".nuget/packages/newtonsoft.json/13.0.3/newtonsoft.json.13.0.3.nupkg",
                 ".local/share/NuGet/http-cache/abc/list_newtonsoft.json.dat",
                 ".gradle/caches/modules-2/files-2.1/com.google/guava.jar", ".gradle/caches/transforms-4/x/out.jar",
                 ".gradle/daemon/8.10.2/daemon-123.out.log",
                 ".android/cache/sdkbin-1_abcd-repository2-3.xml",
                 ".dartServer/.analysis-driver/abc.resolved",
                 ".pub-cache/hosted/pub.dev/http-1.2.2/lib/http.dart", ".pub-cache/git/cache/flutter_x-abc/HEAD",
                 ".hex/packages/hexpm/jason-1.4.4.tar",
                 ".ivy2/cache/org.scala-lang/scala-library/jars/scala-library-2.12.20.jar",
                 ".sbt/boot/scala-2.12.20/lib/scala-library.jar",
                 ".gem/ruby/3.3.0/cache/rake-13.2.1.gem", ".gem/specs/index.rubygems.org%443/quick/rake.gemspec",
                 ".cache/puppeteer/chrome/mac_arm-131.0.6778.85/chrome-mac-arm64/Chrome",
                 ".cache/puppeteer/chrome-headless-shell/mac_arm-131.0.6778.85/chrome-headless-shell",
                 "Library/Caches/ms-playwright/chromium-1140/chrome-mac/Chromium",
                 "Library/Caches/ms-playwright/webkit-2070/pw_run.sh",
                 // An archive an interrupted install left beside the browsers.
                 ".cache/puppeteer/chrome/121.0.6167.85-chrome-mac-arm64.zip"] {
        try home.write(bytes: 20_000, to: path, modified: monthAgo)
    }
    // A daemon log written today, and what lies beside the caches.
    try home.write(bytes: 20_000, to: ".gradle/daemon/8.14/daemon-456.out.log")
    for path in [".m2/settings.xml", ".m2/settings-security.xml", ".nuget/NuGet/NuGet.Config", ".gradle/gradle.properties",
                 ".android/debug.keystore", ".android/adbkey", ".android/avd/Pixel.avd/config.ini", ".hex/hex.config",
                 ".pub-cache/bin/melos", ".pub-cache/global_packages/melos/pubspec.lock",
                 ".mix/archives/hex-2.1.1/hex-2.1.1/ebin/hex.app", ".ivy2/local/com.me/lib/1.0/jars/lib.jar",
                 ".sbt/1.0/global.sbt", ".gem/ruby/3.3.0/gems/rake-13.2.1/lib/rake.rb",
                 ".gem/ruby/3.3.0/specifications/rake-13.2.1.gemspec", "Library/Caches/ms-playwright/.links/abc123"] {
        try home.write(bytes: 2_000, to: path, modified: monthAgo)
    }
    return home
}

private func relative(_ item: JunkItem, in home: TemporaryDirectory) -> String {
    String(CleanupPlan.canonicalPath(item.url).dropFirst(CleanupPlan.canonicalPath(home.url).count + 1))
}

struct MoreDeveloperCacheTests {
    @Test func listsEachCacheWithItsToolAndHoldsBackSharedStores() async throws {
        let home = try developerHome()
        let categories = await JunkScanner(home: home.url).scan()

        // Everything is a developer cache; Playwright's folder is no longer a user cache of its own.
        #expect(categories.map(\.kind) == [.developerCaches])
        let items = Dictionary(uniqueKeysWithValues: allItems(categories).map { (relative($0, in: home), $0) })
        #expect(Set(items.keys) == [
            ".m2/repository", ".nuget/packages", ".local/share/NuGet/http-cache", ".gradle/caches/modules-2",
            ".gradle/caches/transforms-4", ".gradle/daemon/8.10.2", ".gradle/daemon/8.14", ".android/cache",
            ".dartServer/.analysis-driver", ".pub-cache/hosted", ".pub-cache/git", ".hex/packages/hexpm", ".ivy2/cache", ".sbt/boot/scala-2.12.20",
            ".gem/ruby/3.3.0/cache", ".gem/specs", ".cache/puppeteer/chrome/mac_arm-131.0.6778.85",
            ".cache/puppeteer/chrome-headless-shell/mac_arm-131.0.6778.85", "Library/Caches/ms-playwright/chromium-1140",
            ".cache/puppeteer/chrome/121.0.6167.85-chrome-mac-arm64.zip",
            "Library/Caches/ms-playwright/webkit-2070",
        ])

        // Stores every project downloads again, and test browsers, are never preselected.
        let unselected: [String: String] = [
            ".m2/repository": "Also holds what you installed with mvn install",
            ".nuget/packages": "Every project downloads it again", ".gradle/caches/modules-2": "Every project downloads it again",
            ".ivy2/cache": "Every project downloads it again",
            ".pub-cache/hosted": "Every project downloads it again", ".pub-cache/git": "Every project downloads it again",
            ".cache/puppeteer/chrome/mac_arm-131.0.6778.85": "Tests need it installed again",
            "Library/Caches/ms-playwright/chromium-1140": "Tests need it installed again",
            // Daemon logs follow the log rule.
            ".gradle/daemon/8.14": "Used in the last 7 days",
        ]
        for (path, note) in unselected {
            #expect(items[path]?.selectedByDefault == false, "\(path)")
            #expect(items[path]?.note == note, "\(path)")
        }
        for path in [".local/share/NuGet/http-cache", ".gradle/caches/transforms-4", ".gradle/daemon/8.10.2", ".android/cache",
                     ".dartServer/.analysis-driver", ".hex/packages/hexpm", ".sbt/boot/scala-2.12.20", ".gem/ruby/3.3.0/cache",
                     ".gem/specs", ".cache/puppeteer/chrome/121.0.6167.85-chrome-mac-arm64.zip"] {
            #expect(items[path]?.selectedByDefault == true, "\(path)")
        }
        // Names that say little are shown with their tool.
        #expect(items[".m2/repository"]?.owner == "Maven")
        #expect(items[".android/cache"]?.owner == "Android SDK")
        #expect(items["Library/Caches/ms-playwright/webkit-2070"]?.owner == "Playwright")

        // Every item may be removed by the junk policy, as reviewed.
        let policy = RemovalPolicy(home: home.url)
        for item in items.values {
            #expect(policy.check(item.url, scope: .junk, reviewed: item.fingerprint) == nil, "\(item.url.path)")
        }
    }

    @Test func removalNeverReachesWhatLiesBesideTheCaches() throws {
        let home = try developerHome()
        let policy = RemovalPolicy(home: home.url)
        for path in [".m2", ".m2/settings.xml", ".m2/settings-security.xml", ".m2/repository/org", ".nuget", ".nuget/NuGet",
                     ".pub-cache", ".pub-cache/bin/melos", ".pub-cache/global_packages", ".pub-cache/hosted/pub.dev",
                     ".gradle/gradle.properties", ".android", ".android/debug.keystore", ".android/adbkey", ".android/avd",
                     ".android/cache/sdkbin-1_abcd-repository2-3.xml", ".hex/hex.config", ".hex", ".mix/archives",
                     ".ivy2/local", ".ivy2", ".sbt/1.0", ".sbt", ".gem/ruby/3.3.0/gems", ".gem/ruby/3.3.0/specifications",
                     ".gem/ruby/3.3.0", ".gem/ruby/3.3.0/cache/rake-13.2.1.gem", ".cache/puppeteer", ".cache/puppeteer/chrome",
                     ".cache/puppeteer/chrome/mac_arm-131.0.6778.85/chrome-mac-arm64"] {
            #expect(policy.check(home.path(path), scope: .junk, reviewed: nil) == .outsideAllowedFolders, "\(path)")
        }
    }

    @Test func matchesWholeFoldersAndPatternsExactly() {
        let home = "/Users/me"
        #expect(JunkScanner.exactItemFolder(of: "/Users/me/.m2/repository", home: home) == "/Users/me/.m2")
        #expect(JunkScanner.exactItemFolder(of: "/Users/me/.gem/ruby/3.3.0/cache", home: home) == "/Users/me/.gem/ruby/3.3.0")
        #expect(JunkScanner.exactItemFolder(of: "/Users/me/.local/share/gem/ruby/3.4.0/cache", home: home)
                == "/Users/me/.local/share/gem/ruby/3.4.0")
        #expect(JunkScanner.exactItemFolder(of: "/Users/me/.cache/puppeteer/firefox/stable_133.0", home: home)
                == "/Users/me/.cache/puppeteer/firefox")
        #expect(JunkScanner.exactItemFolder(of: "/Users/me/Library/Caches/go-build", home: home) == "/Users/me/Library/Caches")
        for path in ["/Users/me/.m2/repository/org", "/Users/me/.m2/settings.xml", "/Users/me/.m2", "/Users/me/.gem/ruby/3.3.0/gems",
                     "/Users/me/.gem/ruby/3.3.0/x/cache", "/Users/me/.gem/ruby/../cache", "/Users/me/.gem/ruby//cache",
                     "/Users/me/.cache/puppeteer/chrome", "/Users/me/.cache/puppeteer/chrome/.hidden",
                     "/Users/me/.cache/puppeteer/chrome/v1/Chrome", "/Users/other/.m2/repository", "/Users/me/.Trash/x"] {
            #expect(JunkScanner.exactItemFolder(of: path, home: home) == nil, "\(path)")
        }
    }

    @Test func holdsCachesWhileTheirToolOrAProgramUsesThem() async throws {
        let home = try developerHome()
        // A browser Puppeteer launched runs from its version folder.
        let chrome = CleanupPlan.canonicalPath(home.path(".cache/puppeteer/chrome/mac_arm-131.0.6778.85/chrome-mac-arm64/Chrome"))
        let tools: Set<String> = ["gradledaemon", "org.codehaus.plexus.classworlds.launcher.launcher", "dartaotruntime", "sbt-launch",
                                  "dotnet", "gem", "mix", "sdkmanager", "playwright"]
        let categories = await JunkScanner(home: home.url, runningTools: tools, pathsInUse: PathsInUse([chrome])).scan()
        let items = Dictionary(uniqueKeysWithValues: allItems(categories).map { (relative($0, in: home), $0) })

        let notes: [String: String] = [
            ".gradle/caches/modules-2": "gradle is running", ".gradle/caches/transforms-4": "gradle is running",
            ".gradle/daemon/8.10.2": "gradle is running", ".m2/repository": "mvn is running",
            ".dartServer/.analysis-driver": "dart is running", ".sbt/boot/scala-2.12.20": "sbt is running",
            ".ivy2/cache": "sbt is running", ".nuget/packages": "dotnet is running", ".local/share/NuGet/http-cache": "dotnet is running",
            ".gem/specs": "gem is running", ".hex/packages/hexpm": "mix is running", ".android/cache": "sdkmanager is running",
            "Library/Caches/ms-playwright/webkit-2070": "playwright is running",
            ".cache/puppeteer/chrome/mac_arm-131.0.6778.85": "Used by a running program",
        ]
        for (path, note) in notes {
            #expect(items[path]?.note == note, "\(path)")
            #expect(items[path]?.selectedByDefault == false, "\(path)")
        }
        // Android Studio holds the SDK's cache, IntelliJ IDEA Maven's repository.
        let apps = await JunkScanner(home: home.url, runningBundleIDs: ["com.google.android.studio", "com.jetbrains.intellij"]).scan()
        let held = Dictionary(uniqueKeysWithValues: allItems(apps).map { (relative($0, in: home), $0) })
        #expect(held[".android/cache"]?.note == "App is running")
        #expect(held[".m2/repository"]?.note == "App is running")
    }

    @Test func recognisesHowJavaAndRubyToolsRun() {
        #expect(RunningTools.nameTokens("org.codehaus.plexus.classworlds.launcher.Launcher")
            .contains("org.codehaus.plexus.classworlds.launcher.launcher"))
        #expect(RunningTools.nameTokens("/opt/homebrew/Cellar/sbt/1.10.7/libexec/bin/sbt-launch.jar").contains("sbt-launch"))
        #expect(RunningTools.nameTokens("xsbt.boot.Boot").contains("xsbt.boot.boot"))
        #expect(RunningTools.nameTokens("/usr/local/share/dotnet/dotnet").contains("dotnet"))
        #expect(RunningTools.nameTokens("/opt/homebrew/opt/ruby/bin/gem").contains("gem"))
        #expect(JunkRules.inUseReason(name: "repository", tools: ["mvn", "mvnd", "org.codehaus.plexus.classworlds.launcher.Launcher"],
                                      runningBundleIDs: [], runningTools: ["org.codehaus.plexus.classworlds.launcher.launcher"])
                == "mvn is running")
    }
}

private func allItems(_ categories: [JunkCategory]) -> [JunkItem] { categories.flatMap(\.items) }
