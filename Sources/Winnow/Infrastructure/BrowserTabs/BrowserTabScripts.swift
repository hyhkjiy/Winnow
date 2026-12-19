import Foundation

enum BrowserTabScripts {
  enum Dialect: Sendable {
    case chromium
    case safari
  }

  struct Browser: Sendable {
    let bundleIdentifier: String
    let name: String
    let dialect: Dialect
  }

  enum Action: String { case activate, close }

  static let supportedBrowsers = [
    Browser(bundleIdentifier: "com.google.Chrome", name: "Google Chrome", dialect: .chromium),
    Browser(bundleIdentifier: "com.citrolabs.ego.lite", name: "ego lite", dialect: .chromium),
    Browser(bundleIdentifier: "com.apple.Safari", name: "Safari", dialect: .safari),
  ]

  static func discovery(browser: Browser, processIdentifier: pid_t? = nil) -> String {
    script(
      browser: browser, processIdentifier: processIdentifier,
      body: """
        var result = [];
        var windows = browser.windows();
        for (var i = 0; i < windows.length; i++) {
          var w = windows[i];
          var items = batchTabs(w);
          if (items === null) {
            // 批量读取失败或长度不一致时，退回逐个标签页读取。
            var tabs = w.tabs();
            items = [];
            for (var j = 0; j < tabs.length; j++) {
              var t = tabs[j];
              items.push({title: title(t), url: text(t.url()),
                nativeIdentifier: isChromium ? String(t.id()) : null});
            }
          }
          var b = w.bounds();
          var bounds = Array.isArray(b) ? [b[0], b[1], b[2] - b[0], b[3] - b[1]]
            : [b.x, b.y, b.width, b.height];
          var windowID = Number(w.id());
          if (!isFinite(windowID) || Math.floor(windowID) !== windowID) return {error: 'failed'};
          result.push({id: windowID, title: text(w.name()), bounds: bounds, tabs: items});
        }
        return {windows: result};
        """)
  }

  static func action(_ action: Action, browser: Browser, tab: BrowserTab) -> String {
    let input: [String: Any] = [
      "windowID": tab.windowIdentifier,
      "nativeID": tab.nativeIdentifier ?? "",
      "index": tab.index,
      "fingerprint": BrowserTab.fingerprint(title: tab.title, url: tab.url),
      "siblings": tab.siblingFingerprint,
      "close": action == .close,
    ]
    // JSON is a data literal, never interpolated as executable browser/title/URL text.
    let data = try! JSONSerialization.data(withJSONObject: input, options: [.sortedKeys])
    let literal = String(decoding: data, as: UTF8.self)
      .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
      .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
    return script(
      browser: browser, processIdentifier: tab.processIdentifier,
      body: """
        var wanted = \(literal);
        var windows = browser.windows();
        var found = null;
        if (isChromium) {
          for (var i = 0; i < windows.length; i++) {
            var tabs = windows[i].tabs();
            for (var j = 0; j < tabs.length; j++) {
              if (String(tabs[j].id()) === wanted.nativeID) {
                if (found !== null) return {error: 'ambiguous'};
                found = {window: windows[i], tab: tabs[j], index: j + 1};
              }
            }
          }
          if (found === null) return {error: 'unavailable'};
          if (wanted.close && fingerprint(found.tab) !== wanted.fingerprint) return {error: 'changed'};
        } else {
          var matchingWindows = windows.filter(function(w) { return Number(w.id()) === wanted.windowID; });
          if (matchingWindows.length !== 1) return {error: 'unavailable'};
          var w = matchingWindows[0];
          var tabs = w.tabs();
          var current = tabs.map(function(t) { return fingerprint(t); });
          if (JSON.stringify(current) !== JSON.stringify(wanted.siblings)) return {error: 'changed'};
          if (current.filter(function(f) { return f === wanted.fingerprint; }).length !== 1)
            return {error: 'ambiguous'};
          if (wanted.index < 1 || wanted.index > tabs.length || current[wanted.index - 1] !== wanted.fingerprint)
            return {error: 'changed'};
          found = {window: w, tab: tabs[wanted.index - 1], index: wanted.index};
        }
        if (!sameProcess() || !browser.running()) return {error: 'unavailable'};
        if (wanted.close) {
          // The validated live object is used, never an unvalidated saved tab index.
          found.tab.close();
        } else {
          if (isChromium) {
            found.window.activeTabIndex = found.index;
            try { found.window.minimized = false; } catch (_) {}
          } else {
            found.window.currentTab = found.tab;
            try { found.window.miniaturized = false; } catch (_) {}
          }
          found.window.index = 1;
          browser.activate();
        }
        return {ok: true};
        """)
  }

  private static func script(browser: Browser, processIdentifier: pid_t?, body: String) -> String {
    """
    (function(makeBrowser) {
    function main() {
      var browser = makeBrowser('\(browser.bundleIdentifier)');
      var isChromium = \(browser.dialect == .chromium ? "true" : "false");
      function sameProcess() {
        var expectedPID = \(processIdentifier.map(String.init) ?? "null");
        if (expectedPID === null) return true;
        ObjC.import('AppKit');
        var apps = $.NSRunningApplication.runningApplicationsWithBundleIdentifier('\(browser.bundleIdentifier)');
        for (var n = 0; n < apps.count; n++) {
          if (Number(apps.objectAtIndex(n).processIdentifier) === expectedPID) return true;
        }
        return false;
      }
      function text(value) { return value == null ? '' : String(value); }
      function title(t) { return text(isChromium ? t.title() : t.name()); }
      function fingerprint(t) { var name = title(t); return name.length + ':' + name + text(t.url()); }
      // 每个属性一次 Apple Event 取回整列，而不是每个标签页 2–3 次往返。
      function batchTabs(w) {
        try {
          var titles = isChromium ? w.tabs.title() : w.tabs.name();
          var urls = w.tabs.url();
          var ids = isChromium ? w.tabs.id() : null;
          if (!Array.isArray(titles) || !Array.isArray(urls) || titles.length !== urls.length
            || (ids !== null && (!Array.isArray(ids) || ids.length !== titles.length))) return null;
          var items = [];
          for (var k = 0; k < titles.length; k++) {
            items.push({title: text(titles[k]), url: text(urls[k]),
              nativeIdentifier: ids !== null ? String(ids[k]) : null});
          }
          return items;
        } catch (_) {
          return null;
        }
      }
      try {
        if (!sameProcess() || !browser.running()) return {error: 'unavailable'};
        \(body)
      } catch (e) {
        // Do not return browser error descriptions: they may contain private URLs.
        return {error: Number(e.errorNumber) === -1743 ? 'permission' : 'failed'};
      }
    }
    return JSON.stringify(main());
    })(Application);
    """
  }
}
